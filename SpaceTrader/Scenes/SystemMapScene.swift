import GameContent
import GameCore
import OrbitalMechanics
import SpriteKit

/// The chart only reads the clock. All positions and the rendezvous arc
/// come from OrbitalMechanics, including when replaying a saved journey.
@MainActor
final class SystemMapScene: SKScene {
    static let sunNodeName = "system-sun"
    static let routeNodeName = "route.transfer"
    static let flownNodeName = "route.flown"
    static let shipNodeName = "ship.transfer-marker"
    static let arrivalInterceptNodeName = "route.arrival-intercept"
    static func bodyNodeName(_ id: CelestialBodyID) -> String { "body.\(id.rawValue)" }
    static func orbitNodeName(_ id: CelestialBodyID) -> String { "orbit.\(id.rawValue)" }
    static func bodyLabelNodeName(_ id: CelestialBodyID) -> String { "label.\(id.rawValue)" }
    static func selectionNodeName(_ id: CelestialBodyID) -> String { "selection.\(id.rawValue)" }

    private static let amber = SKColor(red: 1, green: 0.74, blue: 0.33, alpha: 1)
    private static let teal = SKColor(red: 0.43, green: 0.86, blue: 0.82, alpha: 1)
    private static let ink = SKColor(red: 0.008, green: 0.026, blue: 0.045, alpha: 1)

    @MainActor private struct Label {
        let node: SKLabelNode
        let size: CGSize
        var slot = 0

        mutating func place(in layout: inout OrbitLabelLayout, near point: CGPoint, gap: CGFloat) {
            let position = layout.place(size: size, near: point, gap: gap, preferred: &slot)
            node.isHidden = position == nil
            if let position { node.position = position }
        }
    }

    @MainActor private struct Body {
        let definition: CelestialBodyDefinition
        let track: SKShapeNode
        let sprite: SKSpriteNode
        let ring: SKShapeNode?
        var label: Label
        var radius: CGFloat { sprite.size.width / 2 + (ring == nil ? 0 : 5) }
    }

    private struct Course: Equatable {
        let departure: Int64
        let arrival: Int64
        let showShip: Bool
        let markerAsset: ShipFinish?
    }

    private var catalog: GameCatalog?
    private var origin: StationID?
    private var destination: StationID?
    private var course: Course?
    private var projection = OrbitMapProjection(size: .zero, outerAU: 1)
    private var beltLayer: BeltLayer?
    private var showTrojans = true
    private var bodies: [Body] = []
    private let pointerRing = SKShapeNode()
    private(set) var pointedPort: StationID?
    private var routeNodes: [SKNode] = []
    private var flight: ProjectedFlight?
    private var interceptLabel: Label?
    private var ship: SKSpriteNode?
    private var flownLine: SKShapeNode?
    private var flownThrough = 0

    private var clock: OrbitalClock?
    private var localClock = OrbitalClock(seconds: 0)
    private var lastFrameTime: TimeInterval?
    private var displaySeconds = 0.0
    private var lastRenderedSeconds: Double?
    private var reports: [WorldEvent] = []
    private var reducedMotion = false
    private var signalDate: Int64?
    private var previousSignal: [String: String] = [:]

    override init(size: CGSize) {
        super.init(size: size)
        scaleMode = .resizeFill
        anchorPoint = CGPoint(x: 0.5, y: 0.5)
        backgroundColor = Self.ink
    }

    required init?(coder aDecoder: NSCoder) { super.init(coder: aDecoder) }

    func configure(
        catalog: GameCatalog, elapsedSeconds: Int64, origin: StationID?, destination: StationID?,
        quote: TransferQuote? = nil, journey: ActiveJourney? = nil,
        simulationSecondsPerRealSecond: Double = 0,
        clock: OrbitalClock? = nil, preview: Bool = false, markerAsset: ShipFinish? = nil,
        events: [WorldEvent] = [], reducedMotion: Bool = false, showTrojans: Bool = true
    ) {
        let next: Course?
        if let journey {
            next = Course(
                departure: journey.departedAt.elapsedSeconds,
                arrival: journey.arrivesAt.elapsedSeconds, showShip: true, markerAsset: markerAsset
            )
        } else if let quote, quote.feasibility != .invalidRequest {
            next = Course(
                departure: quote.departureElapsedSeconds,
                arrival: quote.arrivalElapsedSeconds, showShip: preview, markerAsset: markerAsset
            )
        } else {
            next = nil
        }
        let mapChanged = self.catalog?.bodies != catalog.bodies || self.catalog?.belt != catalog.belt
            || self.origin != origin || self.destination != destination
        let routeChanged = course != next
        if events != reports || reducedMotion != self.reducedMotion {
            reports = events
            self.reducedMotion = reducedMotion
            signalDate = nil
        }
        self.showTrojans = showTrojans
        self.catalog = catalog
        self.origin = origin
        self.destination = destination
        self.clock = clock
        course = next
        localClock = OrbitalClock(
            seconds: Double(elapsedSeconds), rate: max(0, simulationSecondsPerRealSecond),
            limit: journey.map { Double($0.arrivesAt.elapsedSeconds) }, anchor: lastFrameTime ?? 0
        )
        displaySeconds = clock?.current ?? Double(elapsedSeconds)
        if mapChanged || routeChanged { rebuild(replaceMap: mapChanged) }
        render(at: displaySeconds)
    }

    override func update(_ currentTime: TimeInterval) {
        if lastFrameTime == nil { localClock.anchor = currentTime }
        lastFrameTime = currentTime
        displaySeconds = clock?.current ?? localClock.value(at: currentTime)
        if displaySeconds != lastRenderedSeconds { render(at: displaySeconds) }
    }

    override func didChangeSize(_ oldSize: CGSize) {
        super.didChangeSize(oldSize)
        rebuild(replaceMap: true)
        render(at: displaySeconds)
    }

    /// Also accept a tap on the label. Prefer a direct hit over a nearby
    /// body's extended touch target when planets pass close together.
    func station(at point: CGPoint) -> StationID? {
        let candidates = bodies.filter { $0.definition.id != bodyID(origin) }
        let nearest = candidates.min { distance($0, point) < distance($1, point) }
        let hit = candidates.first { !$0.label.node.isHidden && $0.label.node.frame.contains(point) }
        let selected: Body?
        if let nearest, distance(nearest, point) <= nearest.radius { selected = nearest }
        else if let hit { selected = hit }
        else if let nearest, distance(nearest, point) <= max(22, nearest.radius) { selected = nearest }
        else { selected = nil }
        guard let selected else { return nil }
        return catalog?.stations.values.first { $0.body == selected.definition.id }?.id
    }

    /// Reuse the chart's label and planet hit testing. The ring belongs to
    /// the sprite so that a moving preview cannot leave it behind in space.
    func point(at location: CGPoint?) {
        let next = location.flatMap { station(at: $0) }
        let port = next == destination ? nil : next
        guard port != pointedPort else { return }
        pointerRing.removeFromParent()
        pointedPort = port
        guard let port, let body = bodies.first(where: { $0.definition.id == bodyID(port) }) else { return }
        let radius = body.radius + 4
        pointerRing.path = CGPath(ellipseIn: CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius),
                                  transform: nil)
        pointerRing.strokeColor = Self.teal
        pointerRing.lineWidth = 1.8
        pointerRing.zPosition = 1
        body.sprite.addChild(pointerRing)
    }

    private func distance(_ body: Body, _ point: CGPoint) -> CGFloat {
        hypot(point.x - body.sprite.position.x, point.y - body.sprite.position.y)
    }

    private func bodyID(_ station: StationID?) -> CelestialBodyID? {
        station.flatMap { catalog?.stations[$0]?.body }
    }

    private func rebuild(replaceMap: Bool) {
        guard let catalog, size.width > 0, size.height > 0 else { return }
        let trajectory: TransferTrajectory?
        if let course, let origin, let destination {
            trajectory = catalog.trajectory(
                from: origin, to: destination, departure: course.departure, arrival: course.arrival
            )
        } else { trajectory = nil }

        let outer = catalog.bodies.values.map { $0.orbit.semiMajorAxisAU * (1 + $0.orbit.eccentricity) }.max() ?? 1
        let extent = max(outer, trajectory?.maximumRadiusAU ?? 0)
        let previous = projection
        projection = OrbitMapProjection(size: size, outerAU: extent)
        if replaceMap {
            point(at: nil)
            removeAllChildren()
            previousSignal = [:]
            signalDate = nil
            bodies.removeAll(keepingCapacity: true)
            drawSky()
            beltLayer = BeltLayer(catalog: catalog)
            if let beltLayer { addChild(beltLayer) }
            let ordered = catalog.bodies.values.sorted { $0.orbit.semiMajorAxisAU < $1.orbit.semiMajorAxisAU }
            for body in ordered { addBody(body) }
            // Place destination and origin labels before background bodies.
            let important = [bodyID(destination), bodyID(origin)]
            bodies.sort { a, b in
                (important.firstIndex(of: a.definition.id) ?? 2) < (important.firstIndex(of: b.definition.id) ?? 2)
            }
        } else if previous != projection {
            // An outer transfer can grow beyond the last orbit as the quote changes.
            // Redraw only the orbits, preserving sprites and label placement.
            for body in bodies { body.track.path = projection.orbitPath(body.definition.orbit) }
        }
        for node in routeNodes { node.removeFromParent() }
        routeNodes.removeAll(keepingCapacity: true)
        interceptLabel = nil
        ship = nil
        flownLine = nil
        flownThrough = 0
        flight = trajectory.map { ProjectedFlight(trajectory: $0, projection: projection) }
        if let flight { drawCourse(flight) }
    }

    private func drawSky() {
        // Seeded, batched star and dust paths stay stationary as the clock runs.
        var seed: UInt64 = 731
        func unit() -> CGFloat {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            return CGFloat(seed >> 32) / CGFloat(UInt32.max)
        }
        for layer in 0..<3 {
            let stars = CGMutablePath()
            let count = Int(size.width * size.height / [1_500, 4_200, 16_000][layer])
            for _ in 0..<count {
                let side = [0.8, 1.1, 1.6][layer]
                stars.addRect(CGRect(
                    x: (unit() - 0.5) * size.width, y: (unit() - 0.5) * size.height,
                    width: side, height: side
                ))
            }
            let dust = SKShapeNode(path: stars)
            dust.fillColor = SKColor(white: 0.91, alpha: [0.22, 0.37, 0.64][layer])
            dust.strokeColor = .clear
            dust.zPosition = -10
            addChild(dust)
        }
        let r = 12 * projection.scale
        let sun = SKShapeNode(circleOfRadius: r)
        sun.name = Self.sunNodeName
        sun.fillColor = SKColor(red: 1, green: 0.85, blue: 0.46, alpha: 1)
        sun.strokeColor = SKColor(red: 1, green: 0.59, blue: 0.18, alpha: 0.85)
        sun.lineWidth = 2
        sun.glowWidth = r * 1.6
        sun.zPosition = 1
        addChild(sun)
        let corona = SKShapeNode(circleOfRadius: r * 1.45)
        corona.strokeColor = Self.amber.withAlphaComponent(0.34)
        corona.lineWidth = 0.8
        sun.addChild(corona)
    }

    private func addBody(_ body: CelestialBodyDefinition) {
        let target = body.id == bodyID(destination)
        let home = body.id == bodyID(origin)
        let accent = target ? Self.amber : Self.teal
        let track = SKShapeNode(path: projection.orbitPath(body.orbit))
        track.name = Self.orbitNodeName(body.id)
        track.strokeColor = target || home
            ? accent.withAlphaComponent(0.46)
            : SKColor(red: 0.28, green: 0.49, blue: 0.55, alpha: 0.41)
        track.lineWidth = target || home ? 1.3 : 0.85
        track.zPosition = -2
        addChild(track)

        let diameter = (diameter(for: body.id) + (target || home ? 4 : 0)) * projection.scale
        let texture = catalog?.stations.values.first { $0.body == body.id }?.visualIdentity.mapIconAssetName
            .map { SKTexture(imageNamed: $0) }
        texture?.filteringMode = .nearest
        let sprite = SKSpriteNode(texture: texture, color: .lightGray, size: CGSize(width: diameter, height: diameter))
        sprite.name = Self.bodyNodeName(body.id)
        sprite.zPosition = target || home ? 5 : 4
        addChild(sprite)

        var ring: SKShapeNode?
        if target || home {
            let radius = diameter / 2 + 4 * projection.scale
            let path = CGMutablePath()
            for index in 0..<4 {
                let angle = CGFloat(index) * .pi / 2
                path.move(to: CGPoint(x: radius * cos(angle - 0.5), y: radius * sin(angle - 0.5)))
                path.addArc(center: .zero, radius: radius, startAngle: angle - 0.5, endAngle: angle + 0.5, clockwise: false)
            }
            let marker = SKShapeNode(path: path)
            marker.name = Self.selectionNodeName(body.id)
            marker.strokeColor = accent
            marker.lineWidth = 1.6
            marker.zPosition = 5
            ring = marker
            addChild(marker)
        }

        var title = body.displayName
        if let port = target ? destination : (home ? origin : nil), let catalog {
            let destinationName = catalog.chartName(port)
            if destinationName != title {
                title = size.width >= 560 ? "\(title) · \(destinationName)" : destinationName
            }
        }
        let label = makeLabel(title, color: target || home ? accent : SKColor(white: 0.87, alpha: 1))
        label.node.name = Self.bodyLabelNodeName(body.id)
        addChild(label.node)
        bodies.append(Body(definition: body, track: track, sprite: sprite, ring: ring, label: label))
    }

    private func diameter(for id: CelestialBodyID) -> CGFloat {
        switch id.rawValue {
        case "body.mercury": 20
        case "body.venus": 29
        case "body.earth": 31
        case "body.mars": 26
        case "body.ceres": 21
        case "body.jupiter": 47
        case "body.saturn": 56
        case "body.neptune": 38
        default: 24
        }
    }

    private func makeLabel(_ text: String, color: SKColor) -> Label {
        let node = SKLabelNode(text: text)
        #if os(macOS)
        node.fontName = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold).fontName
        #else
        node.fontName = UIFont.monospacedSystemFont(ofSize: 12, weight: .semibold).fontName
        #endif
        node.fontSize = max(11, 12 * projection.scale)
        node.fontColor = color
        node.horizontalAlignmentMode = .center
        node.verticalAlignmentMode = .center
        node.zPosition = 9
        let size = CGSize(width: ceil(node.frame.width) + 8, height: node.fontSize + 6)
        let backing = SKShapeNode(rectOf: size, cornerRadius: 3)
        backing.strokeColor = .clear
        backing.fillColor = Self.ink.withAlphaComponent(0.88)
        backing.zPosition = -1
        node.addChild(backing)
        return Label(node: node, size: size)
    }

    private func addRouteNode(_ node: SKNode) {
        routeNodes.append(node)
        addChild(node)
    }

    private func drawCourse(_ flight: ProjectedFlight) {
        let showShip = course?.showShip == true
        let route = SKShapeNode(path: flight.path.copy(dashingWithPhase: 0, lengths: [6, 4]))
        route.name = Self.routeNodeName
        route.strokeColor = Self.amber.withAlphaComponent(showShip ? 0.68 : 0.97)
        route.lineWidth = max(1.5, 2.3 * projection.scale)
        route.lineCap = .round
        route.zPosition = 2
        addRouteNode(route)

        let departure = SKShapeNode(circleOfRadius: max(3, 4.5 * projection.scale))
        departure.position = flight.position(0)
        departure.fillColor = Self.teal
        departure.strokeColor = Self.ink
        departure.lineWidth = 1.5
        departure.zPosition = 3
        addRouteNode(departure)

        let arrowPath = CGMutablePath()
        arrowPath.move(to: CGPoint(x: -5, y: 5))
        arrowPath.addLine(to: CGPoint(x: 2, y: 0))
        arrowPath.addLine(to: CGPoint(x: -5, y: -5))
        let arrow = SKShapeNode(path: arrowPath)
        arrow.position = flight.position(0.5)
        arrow.zRotation = flight.heading(0.5)
        arrow.strokeColor = Self.amber
        arrow.lineWidth = 2
        arrow.lineJoin = .round
        arrow.zPosition = 3
        addRouteNode(arrow)

        let intercept = SKShapeNode(circleOfRadius: 7)
        intercept.name = Self.arrivalInterceptNodeName
        intercept.position = flight.position(1)
        intercept.strokeColor = Self.amber
        intercept.lineWidth = 1.8
        intercept.zPosition = 6
        let cross = CGMutablePath()
        for n in [-1, 1] {
            let f = CGFloat(n)
            cross.move(to: CGPoint(x: f * 4, y: 0))
            cross.addLine(to: CGPoint(x: f * 11, y: 0))
            cross.move(to: CGPoint(x: 0, y: f * 4))
            cross.addLine(to: CGPoint(x: 0, y: f * 11))
        }
        let ticks = SKShapeNode(path: cross)
        ticks.strokeColor = Self.amber
        intercept.addChild(ticks)
        addRouteNode(intercept)
        let label = makeLabel("Intercept", color: Self.amber)
        addRouteNode(label.node)
        interceptLabel = label

        guard showShip else { return }
        let flown = SKShapeNode()
        flown.name = Self.flownNodeName
        flown.strokeColor = Self.amber
        flown.lineWidth = max(2, 2.6 * projection.scale)
        flown.glowWidth = 1
        flown.lineCap = .round
        flown.zPosition = 2
        flownLine = flown
        addRouteNode(flown)

        let finish = course?.markerAsset
        // Downsample the full refit once. Nearest-neighbor sampling the
        // 2K plate directly made thin forks shimmer as the marker rotated.
        let texture = finish?.texture(maxWidth: 192) ?? SKTexture(imageNamed: finish?.asset ?? AssetManifest.cicadaDocked.rawValue)
        texture.filteringMode = .linear
        texture.usesMipmaps = true
        let diameter = max(32, 44 * projection.scale)
        let ratio = texture.size().height / max(1, texture.size().width)
        let marker = SKSpriteNode(texture: texture, size: CGSize(width: diameter, height: diameter * ratio))
        marker.name = Self.shipNodeName
        marker.color = .white
        marker.colorBlendFactor = 0.16
        marker.zPosition = 10
        // Mask the overlapping planet and route just behind the hull during
        // departure or approach. Keep the actual position at the centre.
        let radius = diameter * 0.46
        let beacon = SKShapeNode(circleOfRadius: radius)
        beacon.fillColor = SKColor(red: 0.025, green: 0.118, blue: 0.143, alpha: 0.96)
        beacon.strokeColor = Self.teal
        beacon.lineWidth = 1.3
        beacon.glowWidth = 1.6
        beacon.zPosition = -1
        marker.addChild(beacon)

        let pointer = CGMutablePath()
        pointer.move(to: CGPoint(x: radius - 1, y: 3.5))
        pointer.addLine(to: CGPoint(x: radius + 6, y: 0))
        pointer.addLine(to: CGPoint(x: radius - 1, y: -3.5))
        pointer.closeSubpath()
        let nose = SKShapeNode(path: pointer)
        nose.fillColor = Self.teal
        nose.strokeColor = Self.ink
        nose.lineWidth = 0.7
        nose.zRotation = markerHeading
        nose.zPosition = 1
        marker.addChild(nose)
        ship = marker
        addRouteNode(marker)
    }

    private var markerHeading: CGFloat {
        if let marker = course?.markerAsset, marker.asset == marker.design.mapIcon { return .pi / 4 }
        return -0.14
    }

    private func render(at seconds: Double) {
        // Retain placements between consecutive frames, but a seek in the
        // planner must give the same labels and rock masks as a fresh chart.
        if let last = lastRenderedSeconds, seconds < last || seconds - last >= 86_400 {
            interceptLabel?.slot = 0
            for index in bodies.indices { bodies[index].label.slot = 0 }
        }
        lastRenderedSeconds = seconds
        renderSignals(at: seconds)
        var layout = OrbitLabelLayout(bounds: projection.bounds.insetBy(dx: 4, dy: 3), occupied: [])
        func reserve(_ center: CGPoint, _ radius: CGFloat) {
            layout.occupied.append(CGRect(
                x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2
            ))
        }
        reserve(.zero, 16 * projection.scale)
        for body in bodies {
            guard let position = OrbitalPositionCalculator.position(
                for: body.definition.orbit, atDisplaySeconds: seconds
            ) else { continue }
            let point = projection.project(position)
            body.sprite.position = point
            body.ring?.position = point
            reserve(point, body.radius)
        }
        if let flight, let course {
            if let ship {
                let progress = (seconds - Double(course.departure)) / Double(course.arrival - course.departure)
                let time = max(0, min(progress, 1))
                ship.position = flight.position(time)
                // The Cicada texture points northeast in its square canvas.
                ship.zRotation = flight.heading(time) - markerHeading
                reserve(ship.position, ship.size.width / 2 + 4)
                updateFlownLine(flight, through: time)
            }
            let end = flight.position(1)
            reserve(end, 11)
            interceptLabel?.place(in: &layout, near: end, gap: 14)
        }
        for index in bodies.indices {
            let point = bodies[index].sprite.position
            let gap = bodies[index].radius + 3
            bodies[index].label.place(in: &layout, near: point, gap: gap)
        }
        beltLayer?.draw(at: seconds, projection: projection, excluding: layout.occupied,
                        trojans: showTrojans, reducedMotion: reducedMotion)
    }

    /// Markers are children of the projected bodies so they follow both a
    /// live orbit and a scrubbed preview. No new flight or stock is created.
    private func renderSignals(at elapsed: Double) {
        guard let seconds = Int64(exactly: elapsed.rounded(.down)), seconds != signalDate,
              !reports.isEmpty || !previousSignal.isEmpty else { return }
        signalDate = seconds
        let now = GameTime(elapsedSeconds: seconds)
        let open = reports.filter { $0.announcedAt <= now && $0.endsAt > now }
        let flare = open.first { $0.kind == .storm && $0.phase(at: now) == .active }
        if let sun = childNode(withName: Self.sunNodeName) {
            drawSignal(on: sun, key: "sun", event: flare, phase: .active,
                       radius: 20 * projection.scale, solar: true)
        }
        for body in bodies {
            guard let port = catalog?.stations.values.first(where: { $0.body == body.definition.id })?.id else { continue }
            let local = open.filter { $0.affects(port) }
            let started = local.first { report in
                report.phase(at: now) == .active && report.impacts.contains {
                    $0.station == port && report.begins($0) <= now
                }
            }
            let story = started ?? local.first
            let phase: EventPhase = started != nil ? .active : (story?.recoversAt ?? now) <= now ? .recovery : .forecast
            drawSignal(on: body.sprite, key: port.rawValue, event: story, phase: phase, radius: body.radius + 3)
        }
    }

    private func drawSignal(
        on node: SKNode, key: String, event: WorldEvent?, phase: EventPhase, radius: CGFloat, solar: Bool = false
    ) {
        let stamp = event.map { "\($0.id)-\(phase.rawValue)-\(reducedMotion)" }
        guard stamp != previousSignal[key] else { return }
        previousSignal[key] = stamp
        node.childNode(withName: "wire.signal")?.removeFromParent()
        guard let event else { return }
        let arc = CGMutablePath()
        let demand = solar ? event.impacts.map(\.demand).max() : event.impacts.first { $0.station.rawValue == key }?.demand
        let flare = event.kind == .storm && phase == .active
        let exposure = flare ? min(1, CGFloat(demand ?? 0) / 700) : 0
        let segments = solar ? 14 + Int(exposure * 10) : 8
        for index in 0..<segments {
            let angle = .pi * CGFloat(index * 2) / CGFloat(segments)
            let length: CGFloat = solar ? (index.isMultiple(of: 3) ? 5 + 9 * exposure : 3 + 3 * exposure)
                : phase != .active ? 1.8 : flare ? 2.3 + 4.8 * exposure : 3.8
            arc.move(to: CGPoint(x: radius * cos(angle), y: radius * sin(angle)))
            arc.addLine(to: CGPoint(x: (radius + length) * cos(angle), y: (radius + length) * sin(angle)))
        }
        let marker = SKShapeNode(path: arc)
        marker.name = "wire.signal"
        let hot = SKColor(red: 1, green: 0.44, blue: 0.17, alpha: 1)
        marker.strokeColor = phase == .recovery ? Self.teal : phase == .forecast ? Self.amber.withAlphaComponent(0.72) :
            event.kind == .storm || event.kind == .dust || event.kind == .strike ? hot : Self.amber
        marker.lineWidth = solar ? 2.6 : 1.7
        marker.glowWidth = solar ? 3 + 5 * exposure : 0.6 + exposure
        marker.zPosition = -0.5
        node.addChild(marker)
        if !reducedMotion && phase == .active {
            marker.run(.repeatForever(.rotate(byAngle: .pi * 2, duration: solar ? 50 : 26)))
            if flare {
                let duration = 2.0 - Double(exposure) * 0.7
                marker.run(.repeatForever(.sequence([
                    .fadeAlpha(to: 0.62, duration: duration), .fadeAlpha(to: 1, duration: duration)
                ])))
            }
        }
    }

    private func updateFlownLine(_ flight: ProjectedFlight, through time: Double) {
        var index = flownThrough
        while index > 0, flight.samples[index].time > time { index -= 1 }
        while index + 1 < flight.samples.count, flight.samples[index + 1].time <= time { index += 1 }
        guard index != flownThrough else { return }
        flownThrough = index
        let path = CGMutablePath()
        path.move(to: flight.position(0))
        for sample in flight.samples.prefix(index + 1).dropFirst() { path.addLine(to: sample.point) }
        flownLine?.path = path
    }
}
