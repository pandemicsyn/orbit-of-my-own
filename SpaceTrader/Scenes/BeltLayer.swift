import GameContent
import GameCore
import OrbitalMechanics
import SpriteKit

/// One shared texture, always below the plotted tracks. The specks never
/// participate in station selection or change the fitting radius of the chart.
@MainActor
final class BeltLayer: SKNode {
    static let layerName = "map.main-belt"
    private let field: AsteroidField
    private var sprites: [SKSpriteNode] = []
    private var lastProjection: OrbitMapProjection?
    private var lastTime: Double?
    private var drewTrojans = false

    init?(catalog: GameCatalog) {
        guard let belt = catalog.belt, let body = catalog.stations[belt.hub]?.body,
              let primary = catalog.bodies[body]?.orbit else { return nil }
        let giant = catalog.bodies[CelestialBodyID(rawValue: "body.jupiter")]?.orbit
        field = AsteroidField(ceres: primary, jupiter: giant)
        super.init()
        name = Self.layerName
        zPosition = -4
        let texture = SKTexture(imageNamed: belt.marker)
        texture.filteringMode = .linear
        for (i, rock) in field.rocks.enumerated() {
            let sprite = SKSpriteNode(texture: texture)
            sprite.zRotation = Double(i) * 2.4
            sprite.color = rock.group == .main
                ? SKColor(red: 0.93, green: 0.76, blue: 0.55, alpha: 1)
                : SKColor(red: 0.57, green: 0.78, blue: 0.88, alpha: 1)
            sprite.colorBlendFactor = i.isMultiple(of: 3) ? 0.55 : 0.88
            sprite.alpha = 0.36 + 0.45 * rock.magnitude
            sprites.append(sprite)
            addChild(sprite)
        }
    }

    required init?(coder: NSCoder) { nil }

    func draw(at seconds: Double, projection: OrbitMapProjection, excluding regions: [CGRect],
              trojans: Bool, reducedMotion: Bool) {
        // Skip sub-pixel motion while a dock clock is at reading speed.
        // Use absolute display time on every seek, in either direction.
        let resize = lastProjection != projection
        if let lastTime, !resize, drewTrojans == trojans,
           abs(seconds - lastTime) < (reducedMotion ? 86_400 : 8_640) { return }
        lastProjection = projection
        lastTime = seconds
        drewTrojans = trojans
        let masks = regions.map { $0.insetBy(dx: -3, dy: -3) }
        for (index, rock) in field.rocks.enumerated() {
            let node = sprites[index]
            if resize {
                let width = (1.7 + 2.7 * rock.magnitude) * projection.scale
                node.size = CGSize(width: width, height: width * 0.86)
            }
            guard (trojans || rock.group == .main), let location = rock.position(at: seconds) else {
                node.isHidden = true
                continue
            }
            node.position = projection.project(location)
            node.isHidden = masks.contains { $0.contains(node.position) }
        }
    }
}
