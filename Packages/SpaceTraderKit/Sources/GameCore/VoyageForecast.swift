import Foundation
import OrbitalMechanics

public struct VoyageForecast: Equatable, Sendable {
    public let quote: TransferQuote
    public let manifest: FlightManifest
    public let fuelToBuy: Int
    public let topUpCost: Int
    public let elapsedSeconds: Int64
    public let contractIssue: CommandRejection?
    /// Signed through freight that stays aboard for a later port.
    public let signedOnward: Int
    /// The same, by good.
    public let onward: [CommodityID: Int]
    /// The FIFO cost of that onward freight: never part of what is kept.
    public let onwardCost: Int
    /// Signed through jobs this arrival pays, each on its frozen terms.
    public let throughJobs: [ThroughDelivery]
    /// Free cargo the plan leaves aboard: never signed onward freight.
    public var keptUnits: [CommodityID: Int] { manifest.keptUnits(excluding: onward) }
    // Reuse the projected buyer's stock for marginal sizing. This is a
    // transient market snapshot, never a price guarantee on a signed flight.
    let singleSpotListing: MarketListing?
    /// Bids for the free cargo this plan keeps aboard, at the same projected
    /// warehouse. A hypothetical figure: never part of `net`.
    public let keptBids: [CargoSale]
    public var net: Int { manifest.forecastNet }
    public var ratePerDay: Double { Double(net) * Double(CoreLoopCommandHandler.gameDaySeconds) / Double(elapsedSeconds) }
    /// Free units neither delivered nor sold at the destination. Signed
    /// freight for a later port is committed, not unsold.
    public var unsold: Int { manifest.quantity - manifest.forecastQuantity - signedOnward }
}

extension MarketState {
    /// Both predicted and actual arrivals settle guaranteed freight before
    /// any spot sales. Late arrivals release the space without moving goods.
    mutating func deliver(
        _ contract: FreightOffer?, from ship: inout ShipState, catalog: GameCatalog
    ) throws -> CargoSale? {
        guard let contract, lastUpdatedAt <= contract.dueAt else { return nil }
        guard contract.quantity > 0, accepts(contract.lane, commission: contract.commission, catalog: catalog) else {
            throw CommandRejection(.warehouseFull, "The destination cannot receive this shipment.")
        }
        let basis = try ship.consume(contract.commodity, quantity: contract.quantity)
        let credits = contract.payout(at: lastUpdatedAt)
        if let site = catalog.project(for: contract) {
            build(site, with: contract, credits: credits)
        } else if catalog.construction(for: contract.lane) != nil {
            settlement?.fit(quantity: contract.quantity, credits: credits, at: lastUpdatedAt)
        } else {
            listings[contract.commodity]?.stockMilli += contract.quantity * 1_000
        }
        return CargoSale(basis: basis, proceeds: credits, kind: .contract)
    }

    /// Signed lots are never offered, and room held for other signed
    /// freight is never filled by a spot sale.
    func spotSales(
        from ship: ShipState, upTo cargo: [CommodityID: Int], catalog: GameCatalog, holds: WarehouseHolds = nil
    ) throws -> [CargoSale] {
        var sales: [CargoSale] = []
        let free = ship.freeCargo
        for (id, units) in cargo.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            guard let rule = catalog.stations[station]?.marketRules[id], let listing = listings[id] else {
                throw CommandRejection(.unknownCommodity, "No local bid for this cargo.")
            }
            let book = try MarketPricing(rule: rule, listing: listing)
                .holding(holds.reserved(for: id, at: station, catalog: catalog))
            let quantity = min(units, book.warehouseRoom, free[id, default: 0])
            guard quantity > 0 else { continue }
            let order = try book.order(.sell, commodity: id, quantity: quantity)
            let basis = try ship.basis(of: id, quantity: quantity)
            sales.append(CargoSale(basis: basis, proceeds: order.total, kind: .spot))
        }
        return sales
    }
}

/// Local to one comparison of unsigned loads from a fixed game snapshot.
/// A cargo change can move the intercept even on the same route.
struct SpotArrival: Hashable {
    let port: StationID
    let departure, arrival: GameTime
}

public extension GameState {
    func arrivalBids(catalog: GameCatalog) throws -> [CargoSale] {
        try arrivalBids(selecting: nil, catalog: catalog)
    }

    /// Live bids for the selected units of the docked arrival's own cargo,
    /// priced on the FIFO lots that would actually leave the hold. Nil
    /// quotes everything still aboard. Reading a bid never books a sale.
    func arrivalBids(selecting selection: CargoDisposal?, catalog: GameCatalog) throws -> [CargoSale] {
        guard let last = dockedReceipt, last.journey.destination == player.currentStation,
              let market = markets[last.journey.destination] else { return [] }
        let ship = try dockedShip(last.journey.ship, at: last.journey.destination)
        // Only free arrival units are on offer: never signed onward goods,
        // even of the same commodity, nor anything bought at this dock.
        let free = unsoldArrival(last, aboard: ship)
        let units = selection.map { $0.limited(to: free).units } ?? free
        return try market.spotSales(from: ship, upTo: units, catalog: catalog, holds: throughFreightHolds)
    }

    /// The same loaded ship for "now" and "wait". A lapsed offer yields a
    /// labelled spot projection. A signing command must reject that projection.
    /// `keepCargo` keeps every spare unit aboard; otherwise the whole spare
    /// hold is priced, as older commands always recorded.
    func forecast(
        _ quote: TransferQuote, catalog: GameCatalog, offer: FreightOffer? = nil, cabin: CabinReservation? = nil,
        keepCargo: Bool = false
    ) throws -> VoyageForecast {
        try forecast(quote, catalog: catalog, offer: offer, cabin: cabin, spareCargo: keepCargo ? .keep : .sell)
    }

    /// Price the captain's disposition of the spare cargo. Kept goods are
    /// also priced as a hypothetical sale that never counts toward net.
    func forecast(
        _ quote: TransferQuote, catalog: GameCatalog, offer: FreightOffer? = nil, cabin: CabinReservation? = nil,
        spareCargo: SpareCargoDisposition
    ) throws -> VoyageForecast {
        var arrivals: [SpotArrival: MarketState]?
        return try forecast(quote, catalog: catalog, offer: offer, cabin: cabin, spareCargo: spareCargo, spotArrivals: &arrivals)
    }

    internal func forecast(
        _ quote: TransferQuote, catalog: GameCatalog, offer: FreightOffer?, cabin: CabinReservation? = nil,
        spareCargo: SpareCargoDisposition, spotArrivals: inout [SpotArrival: MarketState]?
    ) throws -> VoyageForecast {
        let departure = GameTime(elapsedSeconds: quote.departureElapsedSeconds)
        let arrival = GameTime(elapsedSeconds: quote.arrivalElapsedSeconds)
        let destination = StationID(rawValue: quote.destination.rawValue)
        let origin = StationID(rawValue: quote.origin.rawValue)
        guard let active = player.activeShip else { throw CommandRejection(.unknownShip, "Board a ship to plan a flight.") }
        var ship = try dockedShip(active, at: origin)
        guard departure >= currentTime, currentTime >= .zero, arrival > departure, origin != destination,
              quote.withinTank, quote.fuelRequired > 0, quote.fuelRequired <= ship.fuelCapacity,
              let price = catalog.stations[origin]?.services.propellantUnitPrice, price > 0,
              let target = markets[destination], target.station == destination else {
            throw CommandRejection(.unavailableRoute, "A reliable forecast is unavailable for this route.")
        }
        _ = try catalog.checkedVolume(of: ship)
        if let cabin {
            // Public parties can share a flight with an ordinary job. A
            // private charter guest keeps the cabin to themselves.
            if let offer, offer.lane.exclusiveCabin {
                throw CommandRejection(.capacityConflict, "\(offer.lane.passenger?.name ?? "The charter guest") has chartered the cabin. Fly public passengers on another trip.")
            }
            try checkBoarding(cabin, on: ship, to: destination, at: departure, catalog: catalog)
            guard arrival <= cabin.dueAt else {
                throw CommandRejection(.deadlineMissed, "This flight misses the passengers’ connection. Try a faster burn.")
            }
        }
        let cargo = try ship.manifest()
        var contract: FreightOffer?
        var issue: CommandRejection?
        var singleSpotListing: MarketListing?
        var sales: [CargoSale] = []
        var keptBids: [CargoSale] = []
        var throughJobs: [ThroughDelivery] = []
        var keepsCargo = spareCargo != .sell && !ship.freeCargo.isEmpty
        // A flight that keeps its spare cargo and has no job leaves the
        // destination warehouse untouched. A job always settles first, then
        // through freight signed for this buyer, each on its frozen terms.
        let due = ship.consignments.filter { $0.destination == destination && arrival <= $0.dueAt }
        if offer != nil || !due.isEmpty || (spareCargo != .keep && !ship.freeCargo.isEmpty) {
            let buyer = try projectedBuyer(at: target, from: origin, departure: departure, arrival: arrival,
                                           offer: offer, catalog: catalog, spotArrivals: &spotArrivals)
            var warehouse = buyer.market
            contract = buyer.contract
            issue = buyer.issue
            if let delivery = try warehouse.deliver(contract, from: &ship, catalog: catalog) { sales.append(delivery) }
            // A job delivered here already filled its reserved room. Only
            // holds for work still in custody keep space from the spot sale.
            var holds = throughFreightHolds.active(through: arrival)
            for item in due {
                if let delivery = try warehouse.receive(item, from: &ship, catalog: catalog) {
                    sales.append(delivery)
                    throughJobs.append(ThroughDelivery(offer: item.offer, signedAt: item.signedAt, payment: delivery.proceeds))
                    ship.consignments.removeAll { $0.id == item.id }
                    holds = holds.removing(item.offer)
                }
            }
            // Only free units can be sold; signed onward goods stay aboard.
            let spot = try warehouse.spotSales(from: ship, disposition: spareCargo, catalog: catalog, holds: holds)
            sales += spot
            var remaining = ship.freeCargo
            for item in spot { remaining[item.basis.commodity, default: 0] -= item.basis.quantity }
            let left = remaining.values.contains { $0 > 0 }
            // `ship` has released the job's units. Only free goods the captain
            // chose to keep mark the manifest; unsold goods of a whole-hold
            // sale stay unmarked, as before.
            keepsCargo = spareCargo != .sell && left
            if left {
                // Price the kept goods after the planned sale: the bid for
                // every free unit less the part already counted, with the
                // next FIFO lots as their basis.
                var after = ship
                for item in spot { _ = try after.consume(item.basis.commodity, quantity: item.basis.quantity) }
                var whole = after.freeCargo
                var counted: [CommodityID: (units: Int, proceeds: Int)] = [:]
                for item in spot {
                    whole[item.basis.commodity, default: 0] += item.basis.quantity
                    let prior = counted[item.basis.commodity] ?? (0, 0)
                    counted[item.basis.commodity] = (prior.units + item.basis.quantity, prior.proceeds + item.proceeds)
                }
                for bid in try warehouse.spotSales(from: ship, upTo: whole, catalog: catalog, holds: holds) {
                    let item = bid.basis.commodity
                    let sold = counted[item] ?? (0, 0)
                    let extra = bid.basis.quantity - sold.units
                    guard extra > 0 else { continue }
                    keptBids.append(CargoSale(basis: try after.basis(of: item, quantity: extra),
                                              proceeds: max(0, bid.proceeds - sold.proceeds), kind: .spot))
                }
            }
            if offer == nil, cargo.count == 1, let item = cargo.first?.commodity, spot.contains(where: { $0.basis.commodity == item }) {
                singleSpotListing = warehouse.listings[item]
            }
        }
        let total = sales.reduce(Int128(cabin?.payout(at: arrival) ?? 0)) { $0 + Int128($1.proceeds) }
        _ = try checkedCredits(total)
        let units = max(0, quote.fuelRequired - ship.fuel)
        let topUp = try checkedCredits(Int128(units) * Int128(price))
        let value = try checkedCredits(Int128(quote.fuelRequired) * Int128(price))
        let manifest = FlightManifest(
            cargo: cargo, contract: contract, passengers: cabin.map { PassengerFlight(booking: $0, arrival: arrival) },
            fuelValue: value,
            fuelPurchases: try checkedCredits(Int128(ship.fuelPurchasesAtPort) + Int128(topUp)),
            forecastSales: sales, keepExtras: keepsCargo ? true : nil
        )
        return VoyageForecast(
            quote: quote, manifest: manifest, fuelToBuy: units, topUpCost: topUp,
            elapsedSeconds: arrival.elapsedSeconds - currentTime.elapsedSeconds, contractIssue: issue,
            signedOnward: ship.lots.reduce(0) { $0 + ($1.consignment == nil ? 0 : $1.quantity) },
            onward: ship.lots.reduce(into: [:]) { if $1.consignment != nil { $0[$1.commodity, default: 0] += $1.quantity } },
            onwardCost: Int(clamping: ship.lots.reduce(Int128(0)) {
                $0 + ($1.consignment == nil ? 0 : Int128($1.quantity) * Int128($1.unitCost))
            }),
            throughJobs: throughJobs, singleSpotListing: singleSpotListing, keptBids: keptBids
        )
    }

    private func projectedBuyer(
        at target: MarketState, from origin: StationID, departure: GameTime, arrival: GameTime,
        offer: FreightOffer?, catalog: GameCatalog, spotArrivals: inout [SpotArrival: MarketState]?
    ) throws -> (market: MarketState, contract: FreightOffer?, issue: CommandRejection?) {
        // A contract can change both the industry calendar and the space reserved
        // at the buyer. Only spot loads share the unmodified arrival inventory.
        let destination = target.station
        let key = SpotArrival(port: destination, departure: departure, arrival: arrival)
        if offer == nil, let buyer = spotArrivals?[key] { return (buyer, nil, nil) }

        var contract: FreightOffer?
        var issue: CommandRejection?
        let changes = announcedChanges(through: arrival, excluding: offer, catalog: catalog)
        var warehouse = try target.projected(to: departure, changes: changes, catalog: catalog,
                                             reservation: warehouseHolds, events: liveEvents)
        if let offer {
            do {
                var projected = self
                projected.markets[destination] = warehouse
                if let pickup = markets[origin], !changes.isEmpty || pickup.settlement?.nextReview != nil {
                    projected.markets[origin] = try pickup.projected(to: departure, changes: changes, catalog: catalog, events: liveEvents)
                }
                guard offer.destination == destination else {
                    throw CommandRejection(.offerUnavailable, "This job is bound for another port.")
                }
                try projected.checkReservation(offer, at: departure, catalog: catalog)
                guard arrival <= offer.dueAt else {
                    throw CommandRejection(.deadlineMissed, "This flight would miss the delivery deadline.")
                }
                contract = offer
            } catch let error as CommandRejection {
                issue = error
            }
        }
        let pending = contract == nil && offer != nil
            ? announcedChanges(through: arrival, excluding: nil, catalog: catalog) : changes
        if contract == nil && offer != nil && changes != pending {
            warehouse = try target.projected(to: departure, changes: pending, catalog: catalog,
                                             reservation: warehouseHolds, events: liveEvents)
        }
        warehouse = try warehouse.projected(to: arrival, changes: pending, catalog: catalog,
                                            reservation: warehouseHolds + WarehouseHolds(contract, until: arrival),
                                            events: liveEvents)
        if offer == nil { spotArrivals?[key] = warehouse }
        return (warehouse, contract, issue)
    }
}
