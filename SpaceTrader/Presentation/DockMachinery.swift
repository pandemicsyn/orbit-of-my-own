import GameContent
import GameCore
import SpriteKit

/// Each piece hangs from the rail or hinges on a mechanical joint. All
/// travel is in stage coordinates, with approach, braking and dwell times.
@MainActor
final class DockMachinery {
    private static let podWidth: CGFloat = 122
    let node = SKNode()
    private let ram = SKNode()
    private let cables: [SKSpriteNode]
    private let carriage, jaw, dispenser, pod, cut: SKSpriteNode
    private let beacon, work, splash: SKSpriteNode
    private let grains: [SKSpriteNode]
    private let arm: ServiceArm
    private let table, lamp, underTable: SKSpriteNode
    private let art: BerthArt
    private var contents: CommodityID?

    init(art: BerthArt) {
        self.art = art
        node.attach(ram, depth: 1, name: "hoist")
        carriage = art.sprite(AssetManifest.ceresHoist, CGRect(x: 8, y: 89, width: 1239, height: 241),
                              width: 236, parent: ram, depth: 5, name: "carriage")
        jaw = art.sprite(AssetManifest.ceresHoist, CGRect(x: 17, y: 484, width: 1220, height: 312),
                         width: 138, parent: ram, depth: 4, name: "clamps")
        jaw.anchorPoint.y = 0
        dispenser = art.sprite(AssetManifest.ceresEquipment, CGRect(x: 223, y: 21, width: 1327, height: 405),
                               width: 131, parent: ram, depth: 3, name: "hopper")
        dispenser.anchorPoint.y = 1
        let locker = ram.attach(SKCropNode(), depth: 3, name: "cargo")
        pod = locker.attach(SKSpriteNode(texture: art.load(nil)), depth: 1, name: "pod")
        pod.size = CGSize(width: Self.podWidth, height: 31)
        pod.anchorPoint.y = 1
        cut = SKSpriteNode(color: .white, size: CGSize(width: 170, height: 900))
        cut.anchorPoint.y = 0
        locker.maskNode = cut
        let rig = ram
        cables = [-1, 1].flatMap { sign -> [SKSpriteNode] in
            [0, 1].map { edge in
                let rope = SKSpriteNode(color: edge == 0 ? .black : .lightGray,
                                        size: CGSize(width: edge == 0 ? 4 : 1, height: 1))
                rope.anchorPoint.y = 1
                rope.place(CGFloat(sign * 33 - edge), 51)
                return rig.attach(rope, depth: 1)
            }
        }
        beacon = art.light(BerthArt.warm, 96, 71, parent: ram, depth: 6)
        beacon.place(-54, 25)
        work = art.light(BerthArt.warm, 232, 115, parent: ram, depth: 6)
        splash = art.light(BerthArt.warm, 182, 96, parent: ram, depth: 6)
        let grade = [CGRect(x: 315, y: 153, width: 243, height: 173),
                     CGRect(x: 551, y: 481, width: 305, height: 210),
                     CGRect(x: 704, y: 912, width: 260, height: 178)]
        grains = (0..<31).map { index in
            let chip = art.sprite(AssetManifest.ceresOre, grade[index % 3], width: CGFloat(6 + index * 7 % 11),
                                  parent: rig, depth: 2)
            chip.color = BerthArt.warm
            chip.colorBlendFactor = 0.18
            return chip
        }
        table = art.sprite(AssetManifest.ceresEquipment, CGRect(x: 607, y: 473, width: 562, height: 87),
                           width: 155, parent: node, depth: 0, name: "receivingTable")
        table.anchorPoint.y = 0.78
        lamp = art.light(BerthArt.warm, 145, 58, parent: table, depth: 1)
        underTable = art.light(.black, 263, 45, parent: node, depth: -1, shadow: true)
        underTable.alpha = 0.89
        arm = ServiceArm(art: art, parent: node)
    }

    func layout(_ f: BerthFraming) {
        ram.setScale(f.module)
        table.setScale(f.module)
        table.place(f.pier)
        underTable.setScale(f.module)
        underTable.place(f.pier.x, f.pier.y + 17 * f.module)
        // The packet's narrow hatch takes a smaller pair of lifting jaws.
        // Its jaws and the freight pod must still meet at the same scale.
        // SpriteKit reports the current scale in sprite.size. Always start
        // with the unscaled width when refitting the same lifted container.
        let spread = min(1, f.hatchWidth / (Self.podWidth * f.module))
        for part in [jaw, pod] {
            part.xScale = spread
            part.yScale = spread
        }
        for (index, wire) in cables.enumerated() {
            wire.position.x = (index < 2 ? -33 : 33) * spread - CGFloat(index % 2)
        }
        arm.layout(f)
    }

    /// Cargo pods enter *behind* the near rim of the hatch. Run the very
    /// same lift in reverse for a sale, including the pickup at the ship.
    private func parcel(_ f: BerthFraming, _ lift: CargoLift, _ age: CGFloat) -> CGPoint {
        let t = lift.parcelTime(age)
        let item: CommodityID?
        switch lift.handling {
        case .load(let id): item = id
        case .unload(let id): item = id
        default: return f.pier
        }
        let transfer = t.ramp(1.62, 3.20) - t.ramp(5.01, 6.40)
        let pickup = t.ramp(0, 0.93) - t.ramp(1.04, 1.92)
        let lower = t.ramp(3.12, 4.12) - t.ramp(4.34, 5.17)
        if contents != item {
            contents = item
            let texture = art.load(item)
            pod.texture = texture
            pod.size.height = pod.size.width * texture.size().height / texture.size().width
        }
        let deck = f.pier.y - (pod.size.height - 14 * pod.yScale) * f.module
        let rim = f.hatch.y + 8 * f.module
        let up = 156 * f.module
        let y = up + (deck - up) * pickup + (rim - up) * lower
        let x = f.pier.x + (f.hatch.x - f.pier.x) * transfer
        if t < 4.27 {
            let top = t < 1.04 ? deck : y
            cut.place(0, t < 2.5 ? 810 / f.module : rim / f.module)
            let release = t.ramp(4.08, 4.26)
            pod.place(0, top / f.module - 14 * pod.yScale * (1 - release))
            pod.isHidden = false
            pod.parent?.isHidden = false
        }
        splash.place(0, rim / f.module)
        splash.alpha = lower * 0.56
        return CGPoint(x: x, y: y)
    }

    private func ore(_ f: BerthFraming, _ lift: CargoLift, _ time: CGFloat) -> CGPoint {
        let reach = time.ramp(1.12, 2.20) - time.ramp(lift.duration - 2.66, lift.duration - 1.28)
        var point = f.bin(lift.bins[0])
        for i in lift.bins.indices.dropFirst() {
            let start = 2.3 + CGFloat(i) * 1.75
            point = point.moving(to: f.bin(lift.bins[i]), by: time.ramp(start - 0.64, start - 0.02))
        }
        let unload = lift.to < lift.from
        let step = max(0, time - 2.12).truncatingRemainder(dividingBy: 1.75)
        let last = 2.3 + CGFloat(lift.bins.count - 1) * 1.75
        let running = time >= 2.12 && time <= last + 1.25 && step < 1.43
        let drop = point.y - 103 * f.module
        let rest = 156 * f.module
        let collect = time.ramp(0, 0.54) - time.ramp(0.6, 1.28)
        let offload = time.ramp(lift.duration - 1.45, lift.duration - 0.65) - time.ramp(lift.duration - 0.6, lift.duration)
        let dock = f.pier.y - 34 * f.module
        let y = rest + (drop - rest) * reach + (dock - rest) * (collect + offload)
        let docked = time < 0.54 || time > lift.duration - 0.64
        dispenser.isHidden = false
        dispenser.place(0, (docked ? dock : y) / f.module - 13)
        if running {
            let flow = step.ramp(0, 0.21) - step.ramp(1.12, 1.43)
            let index = min(lift.bins.count - 1, Int((time - 2.12) / 1.75))
            let endY = point.y / f.module - 27 * CargoLift.level(lift.bins[index], lift.fill(at: time))
            let beginY = y / f.module + 24
            for (index, stone) in grains.enumerated() {
                let seed = CGFloat(index)
                let phase = (time * 2.24 + seed * 0.617).truncatingRemainder(dividingBy: 1)
                let progress = unload ? 1 - phase : phase
                let dx = sin(seed * 13) * (4 + progress * 10)
                stone.place(dx, beginY + progress * progress * (endY - beginY))
                stone.zRotation = seed + time * 8
                stone.alpha = flow
                stone.isHidden = false
            }
            splash.place(0, endY)
            splash.alpha = flow * 0.36
        }
        return CGPoint(x: f.pier.x + (point.x - f.pier.x) * reach, y: y)
    }

    func draw(_ f: BerthFraming, berth: BerthState, time: CGFloat, lift: CargoLift?, age: CGFloat,
              service: CGFloat, fitting: Bool) -> CGFloat {
        pod.parent?.isHidden = true
        dispenser.isHidden = true
        splash.alpha = 0
        for grain in grains { grain.isHidden = true }
        var grip = CGPoint(x: f.pier.x, y: 156 * f.module)
        if let lift {
            grip = lift.bulk ? ore(f, lift, age) : parcel(f, lift, age)
        }
        // Keep motor on the physical rail even on a narrow screen.
        ram.place(grip.x, 0)
        let rail = 39 / f.module
        carriage.place(0, rail)
        beacon.place(-54, rail - 15)
        beacon.alpha = berth.strike ? 0 : (lift == nil ? 0.28 : 0.53) * (0.68 + 0.32 * sin(time * 5.3))
        let bottom = grip.y / f.module
        for wire in cables {
            wire.position.y = -rail - 10
            wire.size.height = max(0, bottom - rail - 10 - 25 * jaw.yScale)
        }
        jaw.place(0, bottom)
        lamp.alpha = lift == nil ? 0.12 : 0.46 + 0.15 * sin(time * 4.2)
        work.place(0, bottom + 6)
        work.alpha = lift == nil ? 0 : 0.28
        let serviceLight = arm.draw(time: time, age: service, fitting: fitting)
        return max(serviceLight, lift == nil ? 0 : min(1, (grip.y / f.hatch.y).unit))
    }
}

/// Two rigid links of equal length. Their elbow is the intersection of the
/// two joint circles on the outside of the ship, never a stretched image.
@MainActor
final class ServiceArm {
    private let base, lower, upper, contact, reflection, shadow: SKSpriteNode
    private let steam: [SKSpriteNode]
    private var mount = CGPoint.zero
    private var socket = CGPoint.zero
    private var length: CGFloat = 1
    private var module: CGFloat = 1

    init(art: BerthArt, parent: SKNode) {
        let segment = CGRect(x: 101, y: 57, width: 1781, height: 253)
        lower = art.sprite(AssetManifest.ceresCoupler, segment, width: 240, parent: parent, depth: 4, name: "lowerArm")
        upper = art.sprite(AssetManifest.ceresCoupler, segment, width: 240, parent: parent, depth: 5, name: "upperArm")
        for piece in [lower, upper] {
            piece.anchorPoint = CGPoint(x: 112.0 / 1781, y: 1 - 132.0 / 253)
        }
        base = art.sprite(AssetManifest.ceresCoupler, CGRect(x: 139, y: 380, width: 1705, height: 372),
                          width: 260, parent: parent, depth: 3, name: "pump")
        base.anchorPoint = CGPoint(x: 0.5, y: 1 - 136.0 / 372)
        shadow = art.light(.black, 422, 76, parent: parent, depth: 2, shadow: true)
        contact = art.light(BerthArt.cold, 176, 154, parent: parent, depth: 6)
        reflection = art.light(BerthArt.cold, 265, 54, parent: parent, depth: 2)
        steam = (0..<14).map { _ in art.light(.lightGray, 56, 78, parent: parent, depth: 7) }
    }

    func layout(_ f: BerthFraming) {
        mount = f.pump
        socket = f.socket
        module = f.module
        length = max(174 * module, hypot(mount.x - socket.x, mount.y - socket.y) * 0.565)
        for piece in [lower, upper] {
            let w = length * 1781 / 1555
            piece.size = CGSize(width: w, height: w * 253 / 1781)
        }
        for piece in [base, contact, reflection, shadow] { piece.setScale(module) }
        base.place(mount)
        shadow.place(mount.x, mount.y + 36 * module)
        reflection.place(mount.x, mount.y + 47 * module)
    }

    static func elbow(from mount: CGPoint, to socket: CGPoint, length: CGFloat) -> CGPoint {
        let dx = socket.x - mount.x, dy = socket.y - mount.y
        let chord = max(0.01, hypot(dx, dy))
        let h = sqrt(max(0, length * length - chord * chord / 4))
        return CGPoint(x: mount.x + dx / 2 - dy * h / chord, y: mount.y + dy / 2 + dx * h / chord)
    }

    func draw(time: CGFloat, age: CGFloat, fitting: Bool) -> CGFloat {
        let reach = age.ramp(0, 1.45) - age.ramp(3.85, 5.52)
        let flow = age.ramp(1.44, 1.72) - age.ramp(3.38, 3.83)
        let rest = CGPoint(x: mount.x + 28 * module, y: mount.y - 44 * module)
        var tip = rest.moving(to: socket, by: reach)
        tip.y -= sin(.pi * reach) * 41 * module
        let pivot = Self.elbow(from: mount, to: tip, length: length)
        lower.place(mount)
        lower.zRotation = atan2(mount.y - pivot.y, pivot.x - mount.x)
        upper.place(pivot)
        upper.zRotation = atan2(pivot.y - tip.y, tip.x - pivot.x)
        contact.place(tip)
        contact.color = fitting ? BerthArt.warm : BerthArt.cold
        contact.alpha = flow * (0.75 + 0.21 * sin(time * (fitting ? 23 : 6)))
        reflection.alpha = 0.12 + flow * 0.51
        for (i, puff) in steam.enumerated() {
            let seed = CGFloat(i)
            let t = ((age - 3.38 - seed * 0.05) / 1.24).unit
            puff.isHidden = t == 0 || t == 1
            guard !puff.isHidden else { continue }
            puff.alpha = 0.16 * sin(.pi * t)
            puff.setScale(module * (0.46 + t * 2.25))
            puff.place(socket.x + (45 + 50 * sin(seed)) * t * module, socket.y - 127 * module * t)
            puff.zRotation = seed + t
        }
        return flow
    }
}
