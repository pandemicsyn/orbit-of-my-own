/// Visual and audio metadata for one catalog entry. Coordinates use the
/// untrimmed source sprite, measured from the top left. Locate the fittings
/// and dock contacts on the actual hull before registering a model.
public struct ShipDesign: Codable, Hashable, Sendable {
    public enum Plating: String, Codable, Sendable {
        case alloy, cobalt, ceramic, enamel, industrial
    }
    public enum DockRig: String, Codable, Sendable {
        case standard, packetHatch, oreBins, liftFrame
    }
    public enum Cabin: String, Codable, Sendable {
        case builder, courier, coldChain, medium, carrier, lightFreight, twoSeat, touring, openFrame, shuttle, jumper
    }

    /// A parallelogram on one solid hull surface. All dimensions use the
    /// full source sprite, including transparent margins. Drop is the change
    /// in y from left to right. Lean is the change in x from top to bottom.
    public struct Hardpoint: Codable, Hashable, Sendable {
        public let name: String
        public let x, y, width, height, drop, lean: Double

        public init(_ name: String, _ x: Double, _ y: Double, _ width: Double, _ height: Double,
                    drop: Double = 0, lean: Double = 0) {
            self.name = name
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.drop = drop
            self.lean = lean
        }

        /// Top-left origin for the painter, guide overlay and asset checks.
        public func point(_ u: Double, _ v: Double) -> SIMD2<Double> {
            SIMD2(x, y) + SIMD2(width, drop) * (u - 0.5) + SIMD2(lean, height) * (v - 0.5)
        }

        public var corners: [SIMD2<Double>] {
            [point(0, 0), point(1, 0), point(1, 1), point(0, 1)]
        }
    }

    public struct Pad: Codable, Hashable, Sendable {
        public let x: Double
        public let y: Double
        public let width: Double

        public init(_ x: Double, _ y: Double, _ width: Double) {
            self.x = x
            self.y = y
            self.width = width
        }
    }

    /// Scene-space width and keel, then two normalized contact points.
    /// The crane and fuel rig follow those points through camera changes.
    public struct Berth: Codable, Hashable, Sendable {
        public let width, bottom, hatchX, hatchY, socketX, socketY: Double

        public init(_ width: Double, _ bottom: Double, hatch: (Double, Double), socket: (Double, Double)) {
            self.width = width
            self.bottom = bottom
            (hatchX, hatchY) = hatch
            (socketX, socketY) = socket
        }
    }

    public let berth: Berth
    public let plating: Plating
    // Unspecified hardpoints remain internal. Never stamp a part on an
    // arbitrary surface or use a cargo socket for a drive.
    public let systemMount: Hardpoint?
    public let driveMount: Hardpoint?
    public let utilityMount: Hardpoint?
    /// Landing feet use independent attachment points for ring habitats,
    /// split drive pods and open frames. The common four-point stance is
    /// deliberately just a convenience for a level cargo deck.
    public let pads: [Pad]

    public static func stance(_ aft: Double, _ near: Double, _ front: Double, _ bow: Double) -> [Pad] {
        [.init(0.20, aft, 0.13), .init(0.35, near, 0.13), .init(0.60, front, 0.13), .init(0.75, bow, 0.13)]
    }

    public let rig: DockRig
    public let landed: String?
    public let mapIcon: String?
    public let cabin: Cabin

    public init(
        plating: Plating = .alloy, systemMount: Hardpoint? = nil,
        driveMount: Hardpoint? = nil, utilityMount: Hardpoint? = nil,
        pads: [Pad] = ShipDesign.stance(0.7, 0.74, 0.8, 0.81),
        berth: Berth = .init(1_108, 683, hatch: (0.5, 0.25), socket: (0.76, 0.58)),
        rig: DockRig = .standard, landed: String? = nil, mapIcon: String? = nil, cabin: Cabin = .builder
    ) {
        self.berth = berth
        self.plating = plating
        self.systemMount = systemMount
        self.driveMount = driveMount
        self.utilityMount = utilityMount
        self.pads = pads
        self.rig = rig
        self.landed = landed
        self.mapIcon = mapIcon
        self.cabin = cabin
    }

    public func placement(for part: ShipSystem) -> Hardpoint? {
        part.spec.isDrive ? driveMount : systemMount
    }
}
