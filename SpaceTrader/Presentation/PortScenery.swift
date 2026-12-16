import GameContent
import GameCore
import SpriteKit

/// Work behind the deck lives in the coordinate system of the painting.
/// The dock controls and the ship's handling stay independent of this layer.
@MainActor
protocol PortActivity: AnyObject {
    func draw(_ state: BerthState, shift: DockShift, time: CGFloat)
}

@MainActor
extension PortInterior {
    var ambient: SKColor {
        switch self {
        case .ceres: SKColor(red: 0.12, green: 0.32, blue: 0.53, alpha: 1)
        case .arcadia: SKColor(red: 0.64, green: 0.27, blue: 0.20, alpha: 1)
        case .gateway: SKColor(red: 0.08, green: 0.50, blue: 0.55, alpha: 1)
        case .aerostat: SKColor(red: 0.88, green: 0.49, blue: 0.17, alpha: 1)
        case .helios: SKColor(red: 0.77, green: 0.28, blue: 0.045, alpha: 1)
        case .quiet: SKColor(red: 0.37, green: 0.24, blue: 0.52, alpha: 1)
        case .stillwater: SKColor(red: 0.87, green: 0.34, blue: 0.08, alpha: 1)
        case .farSound: SKColor(red: 0.16, green: 0.27, blue: 0.76, alpha: 1)
        case .freeport: SKColor(red: 0.06, green: 0.36, blue: 0.67, alpha: 1)
        }
    }

    /// Only the exterior can contain a departing liner. At the Gateway a
    /// ship has to disappear behind each rib of the glass conservatory.
    func outside(_ city: SKNode) -> SKCropNode {
        switch self {
        case .ceres:
            return city.opening(CGRect(x: 394, y: 76, width: 1184, height: 232),
                                depth: 1, name: "upperGallery")
        case .arcadia:
            return city.opening([[(311, 154), (1627, 154), (1647, 169), (1499, 434),
                                  (446, 434), (294, 168)]], depth: 1, name: "window")
        case .gateway:
            return Gateway.windows(in: city)
        case .aerostat:
            return city.opening([[(409, 39), (1538, 39), (1607, 110), (1658, 209), (1584, 448),
                                  (1541, 520), (391, 520), (318, 367), (281, 185), (349, 86)]],
                                depth: 1, name: "sky")
        case .helios:
            return city.opening([[(278, 86), (1060, 86), (1060, 378), (457, 378), (406, 274)]],
                                depth: 1, name: "gallery")
        case .quiet:
            return city.opening([[(283, 193), (346, 133), (1594, 133), (1657, 193),
                                  (1657, 436), (1597, 495), (345, 495), (283, 436)]],
                                depth: 1, name: "basin")
        case .stillwater:
            return city.opening([[(160, 209), (204, 132), (249, 107), (1637, 107), (1643, 194),
                                  (1610, 260), (1504, 298), (1504, 450), (1450, 488), (585, 488),
                                  (160, 400)]], depth: 1, name: "refinery")
        case .farSound:
            return city.opening([[(274, 166), (360, 87), (546, 87), (546, 104), (646, 104),
                                  (646, 87), (766, 87), (766, 108), (858, 108), (858, 87),
                                  (1154, 88), (1154, 115), (1255, 115), (1255, 93), (1547, 100),
                                  (1648, 156), (1709, 260), (1730, 371), (1701, 473),
                                  (1640, 541), (301, 541), (229, 469), (218, 335)]],
                                depth: 1, name: "collectionBay")
        case .freeport:
            return city.opening([[(421, 190), (561, 118), (680, 44), (1371, 44), (1568, 181),
                                  (1575, 253), (1374, 384), (591, 350), (402, 244)]],
                                depth: 1, name: "sky")
        }
    }
}

@MainActor
final class PortScenery {
    private static let wallWidth: CGFloat = 260
    let background = SKNode()
    let foreground = SKNode()
    private let city = SKNode()
    private let work: any PortActivity
    private let metal, nearLeft, nearRight: SKSpriteNode
    private let sides: [SKSpriteNode]
    private let shutters = SKNode()
    private let shutterLight: SKSpriteNode
    private let flags = SKNode()
    private let warehouse: DockStores
    private let traffic: PortTraffic
    private var shift = DockShift()

    init(_ interior: PortInterior, art: BerthArt) {
        background.attach(city, depth: 0)
        metal = art.sprite(interior.apron, width: BerthFraming.width, parent: city, depth: 0,
                           name: interior == .ceres ? "mine" : interior.apron.rawValue)
        metal.anchorPoint = CGPoint(x: 0, y: 1)
        metal.color = SKColor(red: 0.04, green: 0.11, blue: 0.21, alpha: 1)
        // An extra-wide dealer panel reveals the next bay of each wall.
        // Only this static strip can stretch. The painted horizon, ships,
        // planet, window masks and working machinery stay at one scale.
        sides = [false, true].map { [city] right in
            let edge = right ? BerthFraming.width : 0
            let rect = CGRect(x: right ? edge - Self.wallWidth : 0, y: 0,
                              width: Self.wallWidth, height: BerthFraming.height)
            let wall = art.sprite(interior.apron, rect, width: rect.width, parent: city,
                                  depth: -1, name: right ? "wall.right" : "wall.left")
            wall.anchorPoint = CGPoint(x: right ? 1 : 0, y: 1)
            wall.place(edge + (right ? -1 : 1), 0)
            wall.color = .black
            wall.colorBlendFactor = 0.18
            return wall
        }
        let exterior = interior.outside(city)
        work = switch interior {
        case .ceres: CeresMine(art: art, city: city)
        case .arcadia: Arcadia(art: art, city: city, exterior: exterior)
        case .gateway: Gateway(art: art, city: city, exterior: exterior)
        case .aerostat: Aerostat(art: art, city: city, exterior: exterior)
        case .helios: Helios(art: art, city: city)
        case .quiet: QuietWorks(art: art, city: city, exterior: exterior)
        case .stillwater: Stillwater(art: art, city: city)
        case .farSound: FarSound(art: art, city: city, exterior: exterior)
        case .freeport: Freeport(art: art, city: city, exterior: exterior)
        }
        traffic = PortTraffic(art: art, exterior: exterior, interior: interior)
        warehouse = DockStores(art: art, parent: background, interior: interior)

        city.attach(shutters, depth: 4, name: "shutters")
        let mine = interior == .ceres
        let profile: (row: CGFloat, width: CGFloat) = switch interior {
        case .arcadia: (716, 1460)
        case .gateway: (405, 1430)
        case .aerostat: (405, 1370)
        case .helios: (93, 1550)
        case .quiet: (405, 1420)
        case .stillwater: (405, 1610)
        case .farSound: (716, 1560)
        case .freeport: (93, 1390)
        case .ceres: (93, 1270)
        }
        let shield = art.sprite(AssetManifest.dockShields,
                                CGRect(x: 32, y: profile.row, width: 1472, height: 241),
                                width: profile.width, parent: shutters, depth: 0)
        shield.anchorPoint.y = 0
        shield.place(BerthFraming.center, 0)
        shutterLight = art.light(BerthArt.warm, 1510, 480, parent: shutters, depth: 1)
        shutterLight.place(BerthFraming.center, 0)
        city.attach(flags, depth: 6, name: "pickets")
        for x: CGFloat in [454, 1488] {
            let flag = art.sprite(AssetManifest.ceresPickets, width: 137, parent: flags, depth: 0)
            flag.place(x, 178)
        }

        let left = mine ? CGRect(x: 0, y: 425, width: 496, height: 403) :
                          CGRect(x: 0, y: 369, width: 602, height: 518)
        let right = mine ? CGRect(x: 972, y: 345, width: 564, height: 484) :
                           CGRect(x: 1122, y: 369, width: 652, height: 518)
        let guardRail = [.quiet, .stillwater, .farSound].contains(interior)
        nearLeft = art.sprite(interior.wings, guardRail ? CGRect(x: 0, y: 445, width: 683, height: 442) : left, width: mine ? 402 : 360,
                              parent: foreground, depth: 0, name: "foreground.left")
        nearLeft.anchorPoint = CGPoint(x: 0, y: 0)
        nearRight = art.sprite(interior.wings, guardRail ? CGRect(x: 1095, y: 445, width: 679, height: 442) : right, width: mine ? 421 : 390,
                               parent: foreground, depth: 0, name: "foreground.right")
        nearRight.anchorPoint = CGPoint(x: 1, y: 0)
    }

    func layout(_ f: BerthFraming) {
        for wall in sides {
            wall.isHidden = f.extraWall == 0
            wall.xScale = -max(1, (f.extraWall + 2) / Self.wallWidth)
        }
        let mid = BerthFraming.center
        warehouse.layout(f)
        nearLeft.setScale(f.module)
        nearRight.setScale(f.module)
        nearLeft.place(mid - f.span / 2, 835)
        nearRight.place(mid + f.span / 2, 838)
    }

    func depart(at time: CGFloat) { traffic.depart(at: time) }

    func draw(_ state: BerthState, time: CGFloat, reduced: Bool, sound: DockSound? = nil) {
        shift.sound = reduced || state.strike ? nil : sound
        shift.advance(to: time, state: state, snap: reduced)
        metal.colorBlendFactor = max(shift.banner * 0.37, shift.shutter * 0.23)
        for wall in sides { wall.colorBlendFactor = 0.18 + metal.colorBlendFactor }
        flags.isHidden = shift.banner == 0
        flags.place(0, (shift.banner.ramp(0, 1) - 1) * 317)
        shutters.isHidden = shift.shutter == 0
        shutters.place(0, 21 + shift.shutter * 215)
        shutterLight.alpha = (0.22 + 0.13 * sin(time * 2.8)) * shift.shutter
        warehouse.draw(state, time: time, shift: shift)
        traffic.draw(state, time: time, reduced: reduced)
        work.draw(state, shift: shift, time: time)
    }
}

/// Both sides of the apron show real inventory. Temporary consignments
/// sit on a separate row so a diversion cannot overwrite the stock gauge.
@MainActor
private final class DockStores {
    private let art: BerthArt
    private let floor: CGFloat
    private var stacks = [SKSpriteNode]()
    private var shadows = [SKSpriteNode]()
    private var lamps = [SKSpriteNode]()
    private var crates = [SKSpriteNode]()
    private let arrivals = SKNode()
    private let cutter: HotWork
    private var lastEvents: Set<WorldEventKind> = []

    init(art: BerthArt, parent: SKNode, interior: PortInterior) {
        self.art = art
        floor = interior.storeFloor
        let shelter = parent.attach(SKNode(), depth: 5, name: "stores")
        let goods = interior.stores
        for good in [goods.left, goods.right] {
            let name = String(good.rawValue.dropFirst("commodity.".count))
            for i in 0..<6 {
                if i.isMultiple(of: 2) {
                    let shadow = art.light(.black, 181, 33, parent: shelter, depth: -1, shadow: true)
                    shadow.alpha = 0.75
                    shadows.append(shadow)
                }
                let pile = shelter.attach(SKSpriteNode(texture: art.load(good)),
                                          depth: CGFloat(i % 2), name: name)
                pile.size = CGSize(width: 103, height: 39)
                pile.color = .black
                pile.colorBlendFactor = 0.21
                pile.anchorPoint.y = 0
                stacks.append(pile)
            }
        }
        for _ in 0..<8 {
            lamps.append(art.light(BerthArt.warm, 118, 64, parent: shelter, depth: 2))
        }
        shelter.attach(arrivals, depth: 2, name: "consignment")
        for i in 0..<4 {
            let crate = arrivals.attach(SKSpriteNode(texture: nil, size: CGSize(width: 96, height: 37)), depth: 0)
            crate.place(CGFloat(i % 2) * 96, -CGFloat(i / 2) * 34)
            crate.color = .black
            crate.colorBlendFactor = 0.14
            crates.append(crate)
        }
        cutter = HotWork(art: art, parent: arrivals, color: BerthArt.cold, scale: 0.86)
    }

    /// Keep manufactured containers square to the crane even when the
    /// backdrop is compressed slightly to fit a portrait tablet.
    func layout(_ f: BerthFraming) {
        let left = BerthFraming.width - f.pier.x
        for (i, stack) in stacks.enumerated() {
            let reach = CGFloat((i % 6) / 2) * 102 * f.module
            let x = i < 6 ? left + reach : f.pier.x - reach
            if i.isMultiple(of: 2) {
                shadows[i / 2].setScale(f.module)
                shadows[i / 2].place(x, floor)
            }
            stack.setScale(f.module)
            stack.place(x, floor - CGFloat(i % 2) * 36 * f.module)
        }
        for (i, lamp) in lamps.enumerated() {
            lamp.place(left + (f.pier.x - left) * CGFloat(i) / 7, floor - 6)
            lamp.setScale(f.module)
        }
        arrivals.setScale(f.module)
        arrivals.place(left + 129 * f.module, floor + 23 * f.module)
    }

    func draw(_ state: BerthState, time: CGFloat, shift: DockShift) {
        for (i, stack) in stacks.enumerated() {
            stack.isHidden = i % 6 >= (i < 6 ? state.leftStock.count : state.rightStock.count)
            if i.isMultiple(of: 2) { shadows[i / 2].isHidden = stack.isHidden }
        }
        let events = state.events
        let relay = events.contains(.relay)
        let warning = state.lineStopped
        for (i, lamp) in lamps.enumerated() {
            lamp.color = warning ? .red : relay ? BerthArt.cold : BerthArt.warm
            let pulse = 0.5 + 0.5 * cos(time * 3.9 - CGFloat(i) * 0.9)
            lamp.alpha = warning ? 0.25 + pulse * 0.6 : relay ? 0.28 + pulse * 0.71 : shift.shutter * 0.54
        }
        let supplies = events.contains(.convoy) || events.contains(.orchard)
        let parts = events.contains(.scrap) || events.contains(.printer) || events.contains(.foundry)
        let pantry = state.interior == .helios && events.contains(.lift)
        arrivals.isHidden = !supplies && !parts && !pantry && !events.contains(.migration)
        guard !arrivals.isHidden else { return }
        if events != lastEvents {
            for (i, crate) in crates.enumerated() {
                let good = parts && (i.isMultiple(of: 2) || !supplies)
                    ? (events.contains(.scrap) ? "ore" : "machinery")
                    : supplies || pantry || i.isMultiple(of: 2) ? "food" : "water"
                crate.texture = art.load(.init(rawValue: "commodity." + good))
            }
            lastEvents = events
        }
        let t = shift.lineTime.cycle(7.9)
        let duty = t.ramp(0, 0.09) - t.ramp(0.37, 0.44)
        cutter.draw(x: 177 * t, y: -44, time: time, intensity: parts ? duty * shift.lineSpeed : 0)
    }
}

/// Only scheduled passenger sailings launch the large liner. Small carriers
/// are separate traffic for the active dispatches on this port's wire.
@MainActor
private final class PortTraffic {
    private let art: BerthArt
    private let exterior: SKNode
    private let interior: PortInterior
    private var passenger: SKSpriteNode?
    private var takeoff: CGFloat = 0
    private var carriers = [WorldEventKind: SKSpriteNode]()

    init(art: BerthArt, exterior: SKNode, interior: PortInterior) {
        self.art = art
        self.exterior = exterior
        self.interior = interior
    }

    private func craft(_ asset: AssetID, width: CGFloat, name: String) -> SKSpriteNode {
        let sprite = art.sprite(asset, width: width, parent: exterior, depth: 2, name: name)
        sprite.color = interior.ambient
        let wash = art.light(BerthArt.cold, width * 0.6, width * 0.13, parent: sprite, depth: -1)
        wash.place(-width * 0.52, 0)
        wash.alpha = 0.67
        return sprite
    }

    func depart(at time: CGFloat) {
        takeoff = time
        if passenger == nil {
            passenger = craft(AssetManifest.starlinerDocked, width: 196, name: "liner")
        }
    }

    func draw(_ state: BerthState, time: CGFloat, reduced: Bool) {
        if let liner = passenger {
            let phase = ((time - takeoff) / 14).unit
            if phase >= 1 || reduced {
                liner.removeFromParent()
                passenger = nil
            } else {
                let along = 0.41 * phase + 0.59 * phase * phase
                let height: CGFloat = interior == .arcadia ? 323 : 249
                let reach: CGFloat = interior == .helios ? 1070 : 1660
                liner.place(132 + reach * along, height - 118 * phase.ramp(0.09, 0.95))
                liner.setScale(1 - 0.29 * phase)
                liner.zRotation = 0.08 + 0.13 * sin(.pi * phase)
                liner.colorBlendFactor = 0.56 + 0.26 * phase
                liner.alpha = 0.86
            }
        }
        let relay = state.events.contains(.relay)
        for kind in [WorldEventKind.relay, .convoy, .migration] {
            guard state.events.contains(kind) else {
                carriers.removeValue(forKey: kind)?.removeFromParent()
                continue
            }
            let express = kind == .relay
            let charter = kind == .migration
            let sprite: SKSpriteNode
            if let existing = carriers[kind] {
                sprite = existing
            } else {
                let asset = express ? AssetManifest.swiftDocked :
                    charter ? AssetManifest.starlinerDocked : AssetManifest.caravelDocked
                sprite = craft(asset, width: express ? 94 : 137, name: kind.rawValue)
                sprite.colorBlendFactor = 0.45
                carriers[kind] = sprite
            }
            let span: CGFloat = express ? 12 : charter ? 42 : 29
            let p = (time / span + (express ? 0.18 : charter ? 0.55 : 0.34)).cycle(1)
            let y: CGFloat = express ? 182 : charter ? 286 : 233
            let limit: CGFloat = interior == .helios ? 1090 : 1710
            sprite.place(145 + p * limit, y + 26 * sin(7 * p) + (relay && !express ? 20 : 0))
            sprite.alpha = 0.85 * (p.ramp(0, 0.12) - p.ramp(0.88, 1))
            sprite.zRotation = -0.09 * cos(7 * p)
        }
    }
}
