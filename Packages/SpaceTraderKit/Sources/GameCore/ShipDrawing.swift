import CoreGraphics
import Foundation
import ImageIO

/// Registration coordinates are integer pixels from the top left. Each
/// tile is a 1:1 crop from one atlas. Only the interior is clipped to stock.
public struct ShipDrawing: Codable, Equatable, Sendable {
    public struct Point: Codable, Equatable, Hashable, Sendable {
        public let x, y: Int
    }
    public struct Slot: Codable, Equatable, Sendable {
        public let part, name, note: String
        public let roots: [Point]
        public let layer: ShipDesign.Layer
    }
    public let stock, sheet, story: String
    public let metres, berthWidth, berthBottom: Int
    public let slots: [Slot]
    public let deck: ShipDesign.Layer
    public let rooms: [ShipDesign.Room]
    public let hatch, socket: Point
    public let pads: [Point]
}

private struct PlateMask {
    let width, height: Int
    let alpha: [UInt8]

    init(_ data: Data) throws {
        // OrbitDocument already checked the type, dimensions, checksum and
        // single-frame restriction before reaching the shipyard compiler.
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data else { throw ContentError("shipDesign.drawing", "Cannot inspect the registered PNG.") }
        width = image.width
        height = image.height
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let rgba = pixels.assumingMemoryBound(to: UInt8.self)
        alpha = (0..<(width * height)).map { rgba[$0 * 4 + 3] }
    }

    func solid(_ p: ShipDrawing.Point, radius: Int = 2) -> Bool {
        guard p.x >= radius, p.y >= radius, p.x < width - radius, p.y < height - radius else { return false }
        for y in (p.y - radius)...(p.y + radius) {
            for x in (p.x - radius)...(p.x + radius) where alpha[y * width + x] < 224 { return false }
        }
        return true
    }

    func span() throws -> Int {
        guard (256...2048).contains(width), height >= 80, width * 2 >= height * 3, width <= 7 * height else {
            throw ContentError("shipDesign.drawing.stock", "Use a wide ship portrait in a fixed transparent frame.")
        }
        var left = width, right = 0, count = 0
        for i in alpha.indices where alpha[i] >= 128 {
            let x = i % width
            left = min(x, left)
            right = max(x, right)
            count += 1
        }
        guard count >= width * height / 16, right - left >= width / 2, left > 0, right < width - 1,
              !alpha.prefix(width).contains(where: { $0 >= 128 }), !alpha.suffix(width).contains(where: { $0 >= 128 }) else {
            throw ContentError("shipDesign.drawing.stock", "Leave clear margins around a visible hull that spans at least half the frame.")
        }
        return right - left + 1
    }
}

extension ShipDrawing {
    func makeDesign(in pin: ContentPin, systems: [ShipSystem],
                    plating: ShipDesign.Plating, cabin: ShipDesign.Cabin) throws -> ShipDesign {
        let field = "shipDesign.drawing"
        guard let hull = pin.document.assets?.first(where: { $0.id == stock }),
              let refits = pin.document.assets?.first(where: { $0.id == sheet }), hull.sha256 != refits.sha256 else {
            throw ContentError(field, "Supply two distinct checked PNGs for the exterior and refits.")
        }
        let frame = try PlateMask(hull.png), atlas = try PlateMask(refits.png)
        let span = try frame.span()
        guard atlas.width >= 8, atlas.height >= 8 else {
            throw ContentError(field + ".sheet", "Supply an assembly atlas with usable tiles.")
        }
        let w = Double(frame.width), h = Double(frame.height)
        try OrbitDocument.label(story, field: field + ".story", limit: 400)
        guard (12...500).contains(metres), (500...1200).contains(berthWidth), (620...720).contains(berthBottom),
              (2...4).contains(pads.count), Set(pads).count == pads.count, hatch != socket,
              ([hatch, socket] + pads).allSatisfy({ frame.solid($0) }),
              let left = pads.map(\.x).min(), let right = pads.map(\.x).max(), right - left >= span / 4 else {
            throw ContentError(field, "Check length, dock camera, distinct loading and fuel contacts and two to four supports on solid metal.")
        }
        let utilities = UtilityFitting.allCases
        let keys = systems.map(\.rawValue) + utilities.map(\.rawValue)
        guard slots.count == keys.count, Set(slots.map(\.part)) == Set(keys) else {
            throw ContentError(field + ".slots", "Register one unique assembly for every licensed system and both utilities.")
        }
        // Bounds checks use subtraction only after checking size. No
        // caller-supplied coordinate can overflow the image arithmetic.
        var tiles: [CGRect] = []
        for part in slots.map(\.layer) + [deck] {
            guard (8...min(atlas.width, frame.width)).contains(part.width),
                  (8...min(atlas.height, frame.height)).contains(part.height),
                  (0...atlas.width - part.width).contains(part.left),
                  (0...atlas.height - part.height).contains(part.top),
                  (0...frame.width - part.width).contains(part.x),
                  (0...frame.height - part.height).contains(part.y) else {
                throw ContentError(field, "Keep each tile inside the atlas and its full destination inside the hull frame.")
            }
            let crop = CGRect(x: part.left, y: part.top, width: part.width, height: part.height)
            guard !tiles.contains(where: { !$0.intersection(crop).isEmpty }) else {
                throw ContentError(field, "Use a separate tile for each exterior assembly and the cutaway.")
            }
            tiles.append(crop)
        }
        func attached(_ p: Point, _ layer: ShipDesign.Layer) -> Bool {
            guard frame.solid(p), p.x >= layer.x + 2, p.x < layer.x + layer.width - 2,
                  p.y >= layer.y + 2, p.y < layer.y + layer.height - 2 else { return false }
            return atlas.solid(Point(x: p.x - layer.x + layer.left, y: p.y - layer.y + layer.top))
        }
        var builderSlots: [ShipSystem: ShipDesign.Hardpoint] = [:]
        var utilitySlots: [UtilityFitting: ShipDesign.Hardpoint] = [:]
        for slot in slots {
            try OrbitDocument.label(slot.name, field: field + ".slots.name", limit: 46)
            try OrbitDocument.label(slot.note, field: field + ".slots.note", limit: 240)
            guard (1...4).contains(slot.roots.count), Set(slot.roots).count == slot.roots.count,
                  slot.roots.allSatisfy({ attached($0, slot.layer) }) else {
                throw ContentError(field + ".slots." + slot.part, "Place every root on opaque metal in the stock frame and fitted assembly.")
            }
            for contact in [hatch, socket] where slot.layer.covers(contact, atlas: atlas) {
                throw ContentError(field + ".slots." + slot.part, "Leave the loading hatch and fuel socket clear.")
            }
            let point = ShipDesign.Hardpoint(slot.name, slot.note,
                                            roots: slot.roots.map { SIMD2(Double($0.x), Double($0.y)) }, layer: slot.layer)
            if let system = ShipSystem(rawValue: slot.part) { builderSlots[system] = point }
            if let utility = UtilityFitting(rawValue: slot.part) { utilitySlots[utility] = point }
        }
        for system in builderSlots.values {
            for utility in utilitySlots.values where system.layer.collides(with: utility.layer, atlas: atlas) {
                throw ContentError(field + ".slots", "The builder assembly and utility occupy the same solid pixels.")
            }
        }
        guard (3...12).contains(rooms.count) else { throw ContentError(field + ".rooms", "Mark 3–12 inhabited spaces.") }
        for room in rooms {
            try OrbitDocument.label(room.title, field: field + ".rooms.title", limit: 40)
            try OrbitDocument.label(room.note, field: field + ".rooms.note", limit: 240)
            guard (0..<w).contains(room.x), (0..<h).contains(room.y), (24...w).contains(room.width),
                  attached(Point(x: Int(room.x), y: Int(room.y)), deck) else {
                throw ContentError(field + ".rooms", "Center each view on a visible room inside the pressure section.")
            }
        }
        let berth = ShipDesign.Berth(Double(berthWidth), Double(berthBottom),
                                     hatch: (Double(hatch.x) / w, Double(hatch.y) / h),
                                     socket: (Double(socket.x) / w, Double(socket.y) / h))
        let plan = ShipDesign.Plan(sheet: "wire." + refits.sha256, width: w, height: h, span: Double(span),
                                   metres: metres, story: story, systems: builderSlots, utilities: utilitySlots,
                                   deck: deck, rooms: rooms, berth: berth,
                                   pads: pads.map { .init(Double($0.x) / w, Double($0.y) / h) })
        var design = ShipDesign(plan: plan, plating: plating, cabin: cabin)
        design.plates = .init(stock: hull.png, sheet: refits.png)
        return design
    }
}

private extension ShipDesign.Layer {
    func covers(_ point: ShipDrawing.Point, atlas: PlateMask) -> Bool {
        guard point.x >= x, point.x < x + width, point.y >= y, point.y < y + height else { return false }
        return atlas.alpha[(top + point.y - y) * atlas.width + left + point.x - x] != 0
    }

    func collides(with other: Self, atlas: PlateMask) -> Bool {
        let startX = max(x, other.x), endX = min(x + width, other.x + other.width)
        let startY = max(y, other.y), endY = min(y + height, other.y + other.height)
        guard startX < endX, startY < endY else { return false }
        func ink(_ tile: Self, _ px: Int, _ py: Int) -> Bool {
            atlas.alpha[(tile.top + py - tile.y) * atlas.width + tile.left + px - tile.x] >= 128
        }
        for py in startY..<endY {
            for px in startX..<endX where ink(self, px, py) && ink(other, px, py) { return true }
        }
        return false
    }
}
