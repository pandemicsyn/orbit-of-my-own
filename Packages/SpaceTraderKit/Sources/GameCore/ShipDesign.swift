/// Visual and audio metadata for one catalog entry. Coordinates use the
/// untrimmed source sprite, measured from the top left. A new freighter
/// needs just its side-view asset unless it has custom geometry or art.
public struct ShipDesign: Codable, Hashable, Sendable {
    public enum Plating: String, Codable, Sendable {
        case alloy, cobalt, ceramic, enamel, industrial
    }
    public enum DockRig: String, Codable, Sendable {
        case standard, packetHatch, oreBins
    }
    public enum Cabin: String, Codable, Sendable {
        case builder, courier, coldChain, medium, carrier
    }

    public struct Mount: Codable, Hashable, Sendable {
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
    public let mount: Mount
    public let driveMount: Mount?
    public let utilityMount: Mount
    public let pads: [Double]
    public let rig: DockRig
    public let landed: String?
    public let mapIcon: String?
    public let cabin: Cabin

    public init(
        plating: Plating = .alloy, mount: Mount = .init(0.38, 0.56, 0.23),
        driveMount: Mount? = nil, utilityMount: Mount = .init(0.65, 0.60, 0.18),
        pads: [Double] = [0.7, 0.74, 0.8, 0.81],
        berth: Berth = .init(1_108, 683, hatch: (0.5, 0.25), socket: (0.76, 0.58)),
        rig: DockRig = .standard, landed: String? = nil, mapIcon: String? = nil, cabin: Cabin = .builder
    ) {
        self.berth = berth
        self.plating = plating
        self.mount = mount
        self.driveMount = driveMount
        self.utilityMount = utilityMount
        self.pads = pads
        self.rig = rig
        self.landed = landed
        self.mapIcon = mapIcon
        self.cabin = cabin
    }

    public func placement(for part: ShipSystem) -> Mount {
        part.spec.isDrive ? driveMount ?? mount : mount
    }
}
