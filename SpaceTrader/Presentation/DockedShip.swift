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
    private var stands = [DockStand]()
    private var piles = [SKSpriteNode]()
    private var sling = [SKSpriteNode]()
    private var lamps = [SKSpriteNode]()
    private var hatch: PacketHatch?
    private var lastFill: CGFloat = -1

    init(berth: BerthState, art: BerthArt) {
        let texture = berth.finish.texture() ?? art.texture(AssetID(rawValue: berth.finish.asset))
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

let standScale = w / berth.finish.design.berth.width
        for (index, pad) in berth.finish.design.pads.enumerated() {
            let head = CGPoint(x: w * pad.x, y: h * pad.y)
            let stand = DockStand(art: art, ship: node, index: index)
            stand.node.place(head)
            stand.node.setScale(standScale)
            stands.append(stand)
        }
        if berth.isMassif {
            holds(art)
            lamp(art, x: 1740, y: 268, size: 138)
            lamp(art, x: 160, y: 321, size: 78)
        } else if berth.hasRoofHatch {
            hatch = PacketHatch(art: art, ship: node, hull: texture)
            lamp(art, x: 1637, y: 590, size: 101, color: BerthArt.warm)
            lamp(art, x: 983, y: 348, size: 70, color: BerthArt.warm)
            lamp(art, x: 1393, y: 268, size: 83, color: BerthArt.warm)
        } else if let item = berth.slingCargo {
            // Both skids hang behind the two jaws, clear of the utility
            // under the bow. The first catches on the underside of the truss.
            for row in 0..<2 {
                let skid = node.attach(SKSpriteNode(texture: art.load(item)), depth: 0, name: "sling.\(row)")
                skid.size = CGSize(width: w * 0.381, height: h * 0.239)
                skid.place(w * 0.428, h * (row == 0 ? 0.569 : 0.789))
                skid.zRotation = -0.025
                skid.isHidden = true
                sling.append(skid)
            }
            lamp(art, x: 933, y: 253, size: 86)
            lamp(art, x: 149, y: 327, size: 64)
        }
    }

    private func lamp(_ art: BerthArt, x: CGFloat, y: CGFloat, size: CGFloat, color: SKColor = BerthArt.cold) {
        let light = art.light(color, size, size * 0.68, parent: node, depth: 3)
        light.place(x, y)
        lamps.append(light)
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
            path.addLines(between: outline.map {
                let point = BerthFraming.binPoint($0.0, $0.1)
                return CGPoint(x: point.x, y: -point.y)
            })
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
        for stand in stands { stand.layout(floor: (704 - f.origin.y) / node.yScale) }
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
            pile.place(BerthFraming.binPoint(x, y + 161 * (1 - sqrt(level))))
        }
    }
}

/// The same crosshead, telescopic ram and foot used in the Mining One
/// drawings. Keep the head on the hull and the foot on the bay floor as
/// the ship scales to fit a narrower viewport.
@MainActor
private final class DockStand {
    let node: SKNode
    private let ram, foot, shadow: SKSpriteNode

    init(art: BerthArt, ship: SKNode, index: Int) {
        let assembly = ship.attach(SKNode(), depth: -1, name: "stand.\(index)")
        node = assembly
        func part(_ rect: CGRect, width: CGFloat, name: String) -> SKSpriteNode {
            let sprite = art.sprite(AssetManifest.ceresEquipment, rect, width: width, parent: assembly, depth: 0, name: name)
            sprite.anchorPoint.y = 1
            return sprite
        }
        let head = part(CGRect(x: 607, y: 473, width: 562, height: 87), width: 100, name: "crosshead")
        head.size.height = 16
        ram = part(CGRect(x: 796, y: 556, width: 181, height: 75), width: 34, name: "ram")
        ram.place(0, 14)
        foot = part(CGRect(x: 462, y: 603, width: 851, height: 249), width: 138, name: "foot")
        foot.size.height = 40
        shadow = art.light(.black, 230, 44, parent: node, depth: -1, shadow: true)
    }

    func layout(floor: CGFloat) {
        let clearance = (floor + node.position.y) / node.yScale
        let footY = clearance - foot.size.height
        foot.place(0, footY)
        ram.size.height = max(3, footY - 10)
        shadow.place(0, clearance - 2)
    }
}

/// The Cicada's dorsal plate sits between the aft pallet rack and scanner.
/// Slide the painted halves into the surrounding roof as the case descends.
@MainActor
private final class PacketHatch {
    private let well: SKCropNode
    private let left, right, glow: SKSpriteNode

    init(art: BerthArt, ship: SKNode, hull: SKTexture) {
        well = ship.attach(SKCropNode(), depth: 2, name: "hatch")
        let path = CGMutablePath()
        let floor = [(1069, 261), (1099, 236), (1175, 240), (1144, 266)]
        path.addLines(between: floor.map { CGPoint(x: $0, y: -$1) })
        path.closeSubpath()
        let opening = SKShapeNode(path: path)
        opening.lineWidth = 0
        opening.fillColor = .white
        well.maskNode = opening
        let dark = SKSpriteNode(color: .black, size: CGSize(width: 112, height: 38))
        well.attach(dark, depth: 0).place(1121, 251)
        glow = art.light(BerthArt.warm, 106, 42, parent: well, depth: 1)
        glow.place(1121, 263)
        func door(_ x: CGFloat) -> SKSpriteNode {
            let rect = CGRect(x: x, y: 232, width: 56, height: 38)
            return SKSpriteNode(texture: art.region(rect, in: hull))
        }
        left = well.attach(door(1065), depth: 2)
        right = well.attach(door(1121), depth: 2)
    }

    func open(_ fraction: CGFloat) {
        well.isHidden = fraction <= 0
        guard !well.isHidden else { return }
        left.place(1093 - 56 * fraction, 251 - 4 * fraction)
        right.place(1149 + 56 * fraction, 251 + 4 * fraction)
        glow.alpha = 0.72 * fraction
    }
}
