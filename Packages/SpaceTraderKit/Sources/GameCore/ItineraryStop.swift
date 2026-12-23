import Foundation
import OrbitalMechanics

// The captain's intent for one stop: its port, timing, work, purchases,
// limits and sale on the leg that reaches it. A stop authorizes nothing by
// itself. Its bounds are checked by `VoyageItinerary` (Itinerary.swift) on
// every edit and restore; its prices come from ItineraryProjection.swift.

/// When a stop's leg leaves, after its wait.
public enum StopDeparture: String, Codable, Equatable, Sendable, CaseIterable {
    /// The next efficient window for the loaded burn.
    case window
    /// The last departure that still meets the leg's direct job.
    case latest
}

/// One port on a planned voyage and the work authored for the leg that
/// reaches it. A new stop carries no work, purchase or sale until the
/// captain adds one.
public struct ItineraryStop: Codable, Equatable, Sendable, Identifiable {
    /// Stable identity on its itinerary, separate from the port, so a port
    /// can be visited more than once and an edit names the stop it means.
    public internal(set) var key: Int
    public var port: StationID
    public var burn: BurnProfile
    /// Time at the previous port before this leg departs: after arrival for
    /// a later stop, from the itinerary's ready time for the first.
    public var waitSeconds: Int64
    /// Nil leaves as soon as the wait ends.
    public var departure: StopDeparture?
    /// A direct job delivered here, signed when this leg departs.
    public var offer: FreightOffer?
    /// Public parties who board at the previous port and disembark here.
    public var cabin: CabinReservation?
    /// Ordinary jobs signed when this leg departs, on these reviewed terms,
    /// and delivered here or at a later stop.
    public var through: [FreightOffer]
    /// Goods bought at the previous port before this leg departs.
    public var purchases: [PurchaseLimit]
    /// The most this leg may spend on its purchases and propellant. Nil
    /// follows the quote: a flight by hand spends what it shows, and
    /// approved orders are capped at exactly the quoted spend.
    public var maximumSpend: Int?
    /// Tank units to keep after the burn. Propellant is topped up to it.
    public var fuelReserve: Int
    /// An authorized sale of every free unit at this stop for at least this
    /// total. Nil keeps the cargo aboard. Approved orders sell on arrival.
    /// Flown by hand, the sale is the captain's at the berth, and the next
    /// departure is quoted again from the hold as it is.
    public var minimumSpotProceeds: Int?
    /// Which spare goods that sale offers. With a floor, nil (a plan saved
    /// before per-stop selections) or `.sell` offers every free unit at the
    /// stop; `.sellUnits` offers exactly those units and keeps the rest.
    /// `.keep` sells nothing and has no floor. Read it through `disposition`.
    /// Signed freight is never offered. A quote records the units each stop
    /// sells on its leg, so approving never widens a sale.
    public var spareCargo: SpareCargoDisposition?
    /// What approved orders do when this leg's limits or posted terms fail:
    /// nil stops at the berth and reports; `.flexible(days)` retries daily
    /// within that window. An adaptive alternate is allowed only on the
    /// itinerary's final stop, and never with signed or passenger work.
    public var response: RouteResponse?

    public var id: Int { key }

    public init(
        port: StationID, burn: BurnProfile = .economy, waitSeconds: Int64 = 0, offer: FreightOffer? = nil,
        cabin: CabinReservation? = nil, through: [FreightOffer] = [], purchases: [PurchaseLimit] = [],
        maximumSpend: Int? = nil, fuelReserve: Int = 0, minimumSpotProceeds: Int? = nil, response: RouteResponse? = nil,
        departure: StopDeparture? = nil, spareCargo: SpareCargoDisposition? = nil
    ) {
        self.spareCargo = spareCargo
        key = 0
        self.response = response
        self.port = port
        self.burn = burn
        self.waitSeconds = waitSeconds
        self.departure = departure
        self.offer = offer
        self.cabin = cabin
        self.through = through
        self.purchases = purchases
        self.maximumSpend = maximumSpend
        self.fuelReserve = fuelReserve
        self.minimumSpotProceeds = minimumSpotProceeds
    }

    /// Jobs and parties authored on this stop's leg.
    public var hasWork: Bool { offer != nil || cabin != nil || !through.isEmpty }

    /// The stop's sale as one disposition: `.keep` (no floor), `.sell`
    /// (every free unit; also a floor with no named goods, as older plans
    /// saved it) or `.sellUnits`. The one reading of the sale.
    public var disposition: SpareCargoDisposition {
        guard minimumSpotProceeds != nil else { return .keep }
        switch spareCargo {
        case nil, .sell?: return .sell
        case .keep?: return .keep // Refused by `validate`.
        case .sellUnits(let units)?: return .selling(units)
        }
    }

    /// The explicit units this stop sells, only when the captain named
    /// them. Nil for Keep all and for a sale of every free unit: read
    /// `disposition` to tell those apart.
    public var saleUnits: CargoDisposal? { disposition.units }

    /// Keep every spare unit aboard at this stop.
    public mutating func keepCargo() {
        spareCargo = .keep
        minimumSpotProceeds = nil
    }

    /// Authorize a sale of exactly `units` (or every free unit when nil)
    /// for at least `floor`. An empty selection keeps everything.
    public mutating func sell(_ units: CargoDisposal?, floor: Int) {
        if let units, units.keepsEverything { return keepCargo() }
        spareCargo = units.map(SpareCargoDisposition.sellUnits) ?? .sell
        minimumSpotProceeds = max(0, floor)
    }
}

extension ItineraryStop {
    /// Whether an approved leg is this stop as authored: its port, burn
    /// and work. A route that only shares a destination is not.
    public func authored(_ leg: ScheduledLeg) -> Bool {
        port == leg.destination && burn == leg.burn && offer?.id == leg.offer?.id
            && cabin?.partyIDs == leg.cabin?.partyIDs && through.map(\.id) == leg.through.map(\.id)
    }
}
