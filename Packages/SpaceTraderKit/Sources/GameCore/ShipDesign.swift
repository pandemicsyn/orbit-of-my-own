import Foundation

/// Catalog art and dock geometry. Each ship has a single fixed frame, large
/// enough for any combination of its own structural fittings. All drawing
/// coordinates are measured from the top left, including transparent space.
public struct ShipDesign: Codable, Hashable, Sendable {
    public enum Plating: String, Codable, CaseIterable, Sendable {
        case alloy, cobalt, ceramic, enamel, industrial
    }
    public enum DockRig: String, Codable, Sendable {
        case standard, packetHatch, oreBins, liftFrame
    }
    public enum Cabin: String, Codable, CaseIterable, Sendable {
        case builder, courier, coldChain, medium, carrier, lightFreight, twoSeat, touring, openFrame, shuttle, jumper
        case gasCarrier, gasDepot, express, lineFreight, diplomatic
    }

    /// The source tile and its destination in the fixed frame share the
    /// same pixel scale. A crop can contain more than one disconnected part.
    public struct Layer: Codable, Hashable, Sendable {
        public let left, top, width, height, x, y: Int

        public init(_ left: Int, _ top: Int, _ width: Int, _ height: Int, at x: Int, _ y: Int) {
            self.left = left
            self.top = top
            self.width = width
            self.height = height
            self.x = x
            self.y = y
        }
    }

    /// The roots locate the fixed metal that takes the load. The new
    /// assembly can extend well beyond these points and the factory hull.
    public struct Hardpoint: Codable, Hashable, Sendable {
        public let name, note: String
        public let roots: [SIMD2<Double>]
        public let layer: Layer

        public init(_ name: String, _ note: String, roots: [SIMD2<Double>], layer: Layer) {
            self.name = name
            self.note = note
            self.roots = roots
            self.layer = layer
        }
    }

    public struct Room: Codable, Hashable, Sendable {
        public let title, note: String
        /// Center and horizontal field of view in pixels on the complete ship.
        public let x, y, width: Double

        public init(_ title: String, _ x: Double, _ y: Double, _ width: Double, _ note: String) {
            self.title = title
            self.note = note
            self.x = x
            self.y = y
            self.width = width
        }
    }

    /// A support head in fractional frame coordinates.
    public struct Pad: Codable, Hashable, Sendable {
        public let x, y: Double
        public init(_ x: Double, _ y: Double) {
            self.x = x
            self.y = y
        }
    }

    /// Scene-space width and baseline, then two normalized contact points.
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

    public struct Plan: Codable, Hashable, Sendable {
        public let sheet, story: String
        /// Overall frame, and the unmodified hull's visible span in pixels.
        public let width, height, span: Double
        /// Estimated length for comparing hulls, independent of cargo stats.
        public let metres: Int
        public let systems: [ShipSystem: Hardpoint]
        public let utilities: [UtilityFitting: Hardpoint]
        public let deck: Layer
        public let rooms: [Room]
        public let berth: Berth
        public let pads: [Pad]

        public init(
            sheet: String, width: Double, height: Double, span: Double, metres: Int,
            story: String, systems: [ShipSystem: Hardpoint], utilities: [UtilityFitting: Hardpoint],
            deck: Layer, rooms: [Room], berth: Berth, pads: [Pad]
        ) {
            self.sheet = sheet
            self.width = width
            self.height = height
            self.span = span
            self.metres = metres
            self.story = story
            self.systems = systems
            self.utilities = utilities
            self.deck = deck
            self.rooms = rooms
            self.berth = berth
            self.pads = pads
        }
    }

    /// Approved portable artwork. The bytes belong to the pinned content
    /// and are never copied into the captain's individual ship records.
    public struct Plates: Codable, Hashable, Sendable {
        public let stock, sheet: Data
    }

    public internal(set) var plates: Plates?
    public let plan: Plan?
    public let plating: Plating
    public let rig: DockRig
    public let landed: String?
    public let mapIcon: String?
    public let cabin: Cabin

    public init(
        plan: Plan? = nil, plating: Plating = .alloy, rig: DockRig = .standard,
        landed: String? = nil, mapIcon: String? = nil, cabin: Cabin = .builder
    ) {
        self.plan = plan
        self.plating = plating
        self.rig = rig
        self.landed = landed
        self.mapIcon = mapIcon
        self.cabin = cabin
    }

    public var berth: Berth {
        plan?.berth ?? .init(1_108, 683, hatch: (0.5, 0.25), socket: (0.76, 0.58))
    }

    public var pads: [Pad] {
        plan?.pads ?? [.init(0.20, 0.70), .init(0.35, 0.74), .init(0.60, 0.80), .init(0.75, 0.81)]
    }
}
