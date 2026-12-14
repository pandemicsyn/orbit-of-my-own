import GameContent
import SpriteKit

/// A ship is built in its own image space so reflections, points of contact
/// and the three separate holds stay registered as the camera changes.
@MainActor
final class DockedShip {
    let node = SKNode()
    let aspect: CGFloat
    private let body: SKSpriteNode
    private let source: CGSize
    private var piles = [SKSpriteNode]()
    private var sling = [SKSpriteNode]()
    private var lamps = [SKSpriteNode]()
    private var hatch: PacketHatch?
    private var lastFill: CGFloat = -1

    init(berth: BerthState, art: BerthArt) {
        let texture = berth.finish.texture ?? art.texture(AssetID(rawValue: berth.finish.asset))
        source = texture.size()
        let w = source.width, h = source.height
        aspect = w / max(1, h)
        body = node.attach(SKSpriteNode(texture: texture), depth: 1, name: "hull")
        body.anchorPoint = CGPoint(x: 0, y: 1)
        body.color = berth.interior.ambient
        let pool = art.light(.black, w * 1.42, w * 0.285, parent: node, depth: -3, shadow: true)
        pool.alpha = 0.91
        pool.place(w * 0.47, h * 0.88)
        pool.zRotation = -0.065

        if berth.isMassif {
            for (x, y) in [(317, 653), (713, 708), (1120, 748), (1566, 775)] {
                contact(art, x: CGFloat(x), y: CGFloat(y), width: 258)
            }
            holds(art)
            lamp(art, x: 1715, y: 288, size: 152)
            lamp(art, x: 140, y: 315, size: 74)
        } else if berth.hasRoofHatch {
            hatch = PacketHatch(art: art, ship: node, hull: texture)
            for (x, y) in [(254, 848), (707, 934), (1306, 907)] {
                contact(art, x: CGFloat(x), y: CGFloat(y), width: 406)
            }
            lamp(art, x: 255, y: 330, size: 86)
            lamp(art, x: 1420, y: 650, size: 126)
            lamp(art, x: 672, y: 486, size: 110)
        } else {
            if let item = berth.slingCargo {
                // Keep the clamps in front of the load. The top cassette
                // locks to the truss first, the second hangs below it.
                for row in 0..<2 {
                    let skid = node.attach(SKSpriteNode(texture: art.load(item)), depth: 0, name: "sling.\(row)")
                    skid.size = CGSize(width: w * 0.48, height: h * 0.217)
                    skid.place(w * 0.519, h * (row == 0 ? 0.56 : 0.745))
                    skid.zRotation = -0.055
                    skid.isHidden = true
                    sling.append(skid)
                }
                lamp(art, x: 1022, y: 214, size: 97)
                lamp(art, x: 432, y: 490, size: 79)
            }
            for pad in berth.finish.design.pads {
                let (x, y, width) = (CGFloat(pad.x), CGFloat(pad.y), CGFloat(pad.width))
                let foot = art.sprite(AssetManifest.ceresEquipment,
                                      CGRect(x: 450, y: 478, width: 874, height: 388),
                                      width: w * width, parent: node, depth: 0)
                foot.anchorPoint = CGPoint(x: 0.5, y: 1)
                foot.place(w * x, h * (y - 0.018))
                contact(art, x: w * x, y: h * (y - 0.018) + foot.size.height * 0.95, width: w * 0.22)
            }
        }
    }

    private func lamp(_ art: BerthArt, x: CGFloat, y: CGFloat, size: CGFloat) {
        let light = art.light(BerthArt.cold, size, size * 0.68, parent: node, depth: 3)
        light.place(x, y)
        lamps.append(light)
    }

    private func contact(_ art: BerthArt, x: CGFloat, y: CGFloat, width: CGFloat) {
        let shadow = art.light(.black, width, width * 0.24, parent: node, depth: -2, shadow: true)
        shadow.place(x, y)
        shadow.zRotation = -0.07
        let reflection = art.light(body.color, width * 0.44, width * 0.20, parent: node, depth: -1)
        reflection.place(x, y + width * 0.07)
        reflection.alpha = 0.13
    }

    /// Masks follow the four raised steel ribs and the near rim, allowing
    /// the mounds to rise out of the open bins without painting over steel.
    private func holds(_ art: BerthArt) {
        let outlines: [[(CGFloat, CGFloat)]] = [
            [(352, 245), (397, 192), (509, 125), (514, 65), (811, 65), (811, 177), (697, 245), (666, 289)],
            [(735, 294), (776, 242), (891, 176), (899, 106), (1242, 106), (1242, 221), (1127, 287), (1072, 336)],
            [(1131, 341), (1167, 304), (1313, 222), (1316, 146), (1605, 146), (1605, 301), (1515, 363), (1509, 386)]
        ]
        for (i, outline) in outlines.enumerated() {
            let bin = node.attach(SKCropNode(), depth: 2, name: "bin.\(i)")
            let path = CGMutablePath()
            path.addLines(between: outline.map { CGPoint(x: $0.0, y: -$0.1) })
            path.closeSubpath()
            let mask = SKShapeNode(path: path)
            mask.lineWidth = 0
            mask.fillColor = .white
            bin.maskNode = mask
            let row = [(131, 245), (480, 282), (909, 242)][i]
            let ore = art.sprite(AssetManifest.ceresOre, CGRect(x: 0, y: row.0, width: 1254, height: row.1),
                                 width: 580, parent: bin, depth: 0, name: "ore")
            ore.anchorPoint = CGPoint(x: 0.5, y: 0)
            ore.zRotation = -0.114
            ore.size.height = 181
            piles.append(ore)
        }
    }

    func layout(_ f: BerthFraming) {
        node.place(f.origin)
        node.xScale = f.shipWidth / source.width
        node.yScale = f.shipHeight / source.height
    }

    func draw(fill: CGFloat, time: CGFloat, workLight: CGFloat, alarm: CGFloat, opening: CGFloat) {
        hatch?.open(opening)
        body.colorBlendFactor = 0.11 - 0.085 * workLight
        for (i, lamp) in lamps.enumerated() {
            lamp.alpha = 0.44 + 0.1 * sin(time * 1.5 + CGFloat(i)) + alarm * 0.15
        }
        guard lastFill != fill else { return }
        lastFill = fill
        for (index, skid) in sling.enumerated() {
            skid.isHidden = fill <= CGFloat(index) / CGFloat(sling.count)
        }
        for (index, pile) in piles.enumerated() {
            let level = CargoLift.level(index, fill)
            pile.parent?.isHidden = level == 0
            let x = [578.0, 985, 1369][index]
            let y = [284.0, 330, 377][index]
            pile.place(x, y + 161 * (1 - sqrt(level)))
        }
    }
}

/// The recess of the Cicada illustration is small enough that drawing a
/// second set of doors over its rim would swim as the scale changes. Slide
/// the original two halves of the floor out of sight underneath that rim.
@MainActor
private final class PacketHatch {
    private let well: SKCropNode
    private let left, right, glow: SKSpriteNode

    init(art: BerthArt, ship: SKNode, hull: SKTexture) {
        well = ship.attach(SKCropNode(), depth: 2, name: "hatch")
        let path = CGMutablePath()
        let floor = [(948, 218), (984, 211), (1010, 205), (1040, 205), (1139, 218),
                     (1144, 222), (1119, 234), (1095, 237), (1004, 228), (961, 223)]
        path.addLines(between: floor.map { CGPoint(x: $0, y: -$1) })
        path.closeSubpath()
        let opening = SKShapeNode(path: path)
        opening.lineWidth = 0
        opening.fillColor = .white
        well.maskNode = opening
        let dark = SKSpriteNode(color: .black, size: CGSize(width: 204, height: 36))
        well.attach(dark, depth: 0).place(1046, 221)
        glow = art.light(BerthArt.warm, 211, 67, parent: well, depth: 1)
        glow.place(1046, 234)
        // The doors slide out of this particular ship's painted floor.
        func door(_ x: CGFloat) -> SKSpriteNode {
            let rect = CGRect(x: x, y: 203, width: 102, height: 36)
            return SKSpriteNode(texture: art.region(rect, in: hull))
        }
        left = well.attach(door(944), depth: 2)
        right = well.attach(door(1046), depth: 2)
    }

    func open(_ fraction: CGFloat) {
        well.isHidden = fraction <= 0
        guard !well.isHidden else { return }
        left.place(995 - 102 * fraction, 221 - 10 * fraction)
        right.place(1097 + 102 * fraction, 221 + 10 * fraction)
        glow.alpha = 0.66 * fraction
    }
}
