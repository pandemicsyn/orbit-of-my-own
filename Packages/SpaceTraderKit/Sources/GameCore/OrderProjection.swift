import Foundation
import OrbitalMechanics

/// A point-in-time preview, never serialized. Only public news can move its
/// inventories. The next leg starts from this projected hold and wallet.
public struct LegProjection: Sendable {
    public let start: GameTime
    /// The wallet before this leg's purchases and pump.
    public let startCredits: Int
    public let purchases: [OrderQuote]
    public let fuelCost: Int
    public let receipt: VoyageReceipt
    /// Held by reference: chained projections stay small on the stack.
    private let landed: StateBox
    public var arrival: GameState { landed.value }

    init(start: GameTime, startCredits: Int, purchases: [OrderQuote], fuelCost: Int, receipt: VoyageReceipt, arrival: GameState) {
        self.start = start
        self.startCredits = startCredits
        self.purchases = purchases
        self.fuelCost = fuelCost
        self.receipt = receipt
        landed = StateBox(arrival)
    }

    public var flight: ActiveJourney { receipt.journey }
    public var spend: Int { purchases.reduce(fuelCost) { $0 + $1.total } }
    public var net: Int { receipt.realizedNet }
    public var spotProceeds: Int { receipt.proceeds - receipt.deliveryPayment }
    public var duration: Int64 { flight.arrivesAt.elapsedSeconds - start.elapsedSeconds }
    public var ratePerDay: Double { Double(net) * Double(CoreLoopCommandHandler.gameDaySeconds) / Double(duration) }
}

/// An immutable game state on the heap.
final class StateBox: Sendable {
    let value: GameState
    init(_ value: GameState) { self.value = value }
}

public extension GameTransferPlanner {
    /// The window search needs the actual payload, even if the cargo will
    /// only be purchased later. No stock, money or FIFO lot is committed.
    private func loadedRequest(
        for leg: ScheduledLeg, from state: GameState, catalog: GameCatalog
    ) throws -> TransferRequest {
        guard var ship = state.player.boardedShip else { throw CommandRejection(.unknownShip, "Board a ship first.") }
        var loaded = state
        for buy in leg.purchases {
            try buy.check(at: leg.origin, for: ship, catalog: catalog)
            try ship.load([CargoLot(commodity: buy.item, quantity: buy.quantity, unitCost: 0)])
        }
        loaded.player.ownedShips[ship.id] = ship
        return try request(destination: leg.destination, burnProfile: leg.burn, ship: ship.id,
                           state: loaded, catalog: catalog, cabin: leg.cabin)
    }

    func window(for leg: ScheduledLeg, from state: GameState, catalog: GameCatalog) throws -> GameTime? {
        let input = try loadedRequest(for: leg, from: state, catalog: catalog)
        return transferQuoting.quote(for: input).nextEfficientDepartureElapsedSeconds.map(GameTime.init(elapsedSeconds:))
    }

    /// The signing deadline can be too late for this *loaded* coast. Walk
    /// back from the posting cutoff, then resolve the last feasible interval
    /// to the second. Do not assume that all burns have one continuous window.
    func latestDeparture(for leg: ScheduledLeg, from state: GameState, catalog: GameCatalog) throws -> GameTime? {
        guard let offer = leg.offer else { return leg.departure }
        var input = try loadedRequest(for: leg, from: state, catalog: catalog)
        input.searchForWindow = false
        guard (0...input.fuelCapacity).contains(leg.fuelReserve) else { return nil }
        // Parties sharing the flight bound both ends of the window too.
        let cabin = leg.cabin
        let first = max(offer.postedAt, cabin?.readyAt ?? offer.postedAt, state.currentTime).elapsedSeconds
        let last = min(offer.acceptUntil, offer.dueAt, cabin?.closesAt ?? offer.acceptUntil,
                       state.currentTime.addingDays(TradeInstruction.maximumRouteDays)).elapsedSeconds
        let due = min(offer.dueAt, cabin?.dueAt ?? offer.dueAt).elapsedSeconds
        guard last >= first, first >= 0 else { return nil }
        func possible(_ second: Int64) -> Bool {
            input.departureElapsedSeconds = second
            let flight = transferQuoting.quote(for: input)
            return flight.withinTank && flight.fuelRequired <= input.fuelCapacity - leg.fuelReserve
                && flight.arrivalElapsedSeconds <= due
        }
        if possible(last) { return GameTime(elapsedSeconds: last) }
        var high = last
        while high > first {
            var low = max(first, high - CoreLoopCommandHandler.gameDaySeconds)
            // Include the selected instant even for a very short window.
            if leg.departure.elapsedSeconds > low, leg.departure.elapsedSeconds < high {
                low = leg.departure.elapsedSeconds
            }
            if possible(low) {
                while high - low > 1 {
                    let mid = low + (high - low) / 2
                    if possible(mid) { low = mid } else { high = mid }
                }
                return GameTime(elapsedSeconds: low)
            }
            high = low
        }
        return nil
    }

    /// The loaded landing time for a leg that cannot be flown, so a quote
    /// can show how late it would be. Nothing is committed.
    func landing(for leg: ScheduledLeg, from state: GameState, catalog: GameCatalog) -> GameTime? {
        guard var input = try? loadedRequest(for: leg, from: state, catalog: catalog) else { return nil }
        input.searchForWindow = false
        input.departureElapsedSeconds = leg.departure.elapsedSeconds
        let flight = transferQuoting.quote(for: input)
        guard flight.arrivalElapsedSeconds > leg.departure.elapsedSeconds else { return nil }
        return GameTime(elapsedSeconds: flight.arrivalElapsedSeconds)
    }

    func project(_ leg: ScheduledLeg, from state: GameState, catalog: GameCatalog) throws -> LegProjection {
        try CoreLoopCommandHandler(transferQuoting: transferQuoting).project(leg, from: state, catalog: catalog)
    }
}

extension CoreLoopCommandHandler {
    func project(_ leg: ScheduledLeg, from state: GameState, catalog: GameCatalog) throws -> LegProjection {
        guard let ship = state.player.boardedShip, !state.isTravelling, state.player.currentStation == leg.origin else {
            throw CommandRejection(.wrongStation, "Start each leg at the previous destination.")
        }
        try leg.check(for: ship, catalog: catalog)
        guard leg.departure >= state.currentTime,
              leg.departure <= state.currentTime.addingDays(TradeInstruction.maximumRouteDays) else {
            throw CommandRejection(.deadlineMissed, "The ship cannot reach this window in time.")
        }
        if let cabin = leg.cabin { try state.checkPassengerOffer(cabin, catalog: catalog) }
        var known = catalog
        known.stories = []
        var preview = state
        preview.orders = CaptainOrders()
        if leg.departure > preview.currentTime {
            try preview.advanceDock(to: leg.departure, catalog: known)
        }
        let purchases = try dispatch(leg, ship: ship.id, in: &preview, catalog: known, enforceLimits: false)
        let spend = state.player.credits - preview.player.credits
        guard let flight = preview.activeJourney,
              flight.arrivesAt <= state.currentTime.addingDays(TradeInstruction.maximumRouteDays) else {
            throw CommandRejection(.unavailableRoute, "This flight is beyond the planning horizon.")
        }
        _ = try preview.advanceTravel(to: flight.arrivesAt, catalog: known)
        try sellExtras(leg, ship: ship.id, in: &preview, catalog: known, enforceLimits: false)
        guard let receipt = preview.ledger.latest, receipt.id == flight.id else { throw CommandRejection.arithmetic }
        return LegProjection(
            start: state.currentTime, startCredits: state.player.credits, purchases: purchases, fuelCost: spend - purchases.reduce(0) { $0 + $1.total },
            receipt: receipt, arrival: preview
        )
    }

    /// Used on an isolated candidate state. A failed quote, pump, spending
    /// limit or signature throws away the *entire* proposed departure.
    @discardableResult
    func dispatch(
        _ leg: ScheduledLeg, ship id: ShipID, in state: inout GameState,
        catalog: GameCatalog, enforceLimits: Bool, enforceFloor: Bool = true
    ) throws -> [OrderQuote] {
        guard state.currentTime == leg.departure, state.currentTime <= leg.latestDeparture else {
            throw CommandRejection(.deadlineMissed, "The approved departure window has passed.")
        }
        if let offer = leg.offer, let site = state.closedCustomer(for: offer.lane, catalog: catalog) {
            throw CommandRejection(.offerUnavailable, "\(site.name) closed. This work has been withdrawn.")
        }
        if let offer = leg.offer, let issue = state.settlementWithdrawal(offer.lane, catalog: catalog) {
            throw CommandRejection(.offerUnavailable, issue)
        }
        if let offer = leg.offer, state.board.uniqueOffer(offer.id)?.matches(offer) != true || !offer.isOpen(at: state.currentTime) {
            throw CommandRejection(.offerUnavailable, "\(offer.lane.name) is no longer posted on the approved terms.")
        }
        for job in leg.through {
            guard state.board.uniqueOffer(job.id)?.matches(job) == true else {
                throw CommandRejection(.offerUnavailable, "\(job.lane.name) is no longer posted on the approved terms.")
            }
        }
        let before = state.player.credits
        var loads: [OrderQuote] = []
        for buy in leg.purchases {
            let order = try state.clear(.buy, buy.item, buy.quantity, at: leg.origin, ship: id, catalog: catalog)
            if enforceLimits, order.lastUnitPrice > buy.unitCeiling {
                let item = catalog.commodities[buy.item]?.displayName ?? buy.item.rawValue
                throw CommandRejection(.staleQuote, "\(item) reached \(order.lastUnitPrice) cr per unit, above your \(buy.unitCeiling) cr limit.")
            }
            loads.append(order)
        }
        // Sign at the real departure, after the cargo is aboard. A failure
        // here discards the whole departure, purchases included.
        for job in leg.through {
            try state.consign(job.id, ship: id, catalog: catalog)
        }
        let ship = try state.dockedShip(id, at: leg.origin)
        let quote = try planner.quote(destination: leg.destination, burnProfile: leg.burn, ship: id,
                                      state: state, catalog: catalog, searchForWindow: false, cabin: leg.cabin)
        guard quote.withinTank, quote.fuelRequired > 0,
              leg.fuelReserve <= ship.fuelCapacity - quote.fuelRequired else {
            throw CommandRejection(.insufficientFuel, "The loaded burn and reserve exceed tank capacity. Try a later window or less cargo.")
        }
        let units = max(0, quote.fuelRequired + leg.fuelReserve - ship.fuel)
        if units > 0 {
            let price = catalog.stations[leg.origin]?.services.propellantUnitPrice ?? 0
            let cost = try checkedCredits(Int128(price) * Int128(units))
            guard state.player.credits >= cost else {
                throw CommandRejection(.insufficientCredits, "Fuel needs \(cost) cr after loading. Only \(state.player.credits) cr would remain.")
            }
            _ = try state.refuel(units, at: leg.origin, ship: id, catalog: catalog)
        }
        let spend = before - state.player.credits
        if enforceLimits, spend > leg.maximumSpend {
            throw CommandRejection(.insufficientCredits, "Cargo and fuel cost \(spend) cr, over your \(leg.maximumSpend) cr cap.")
        }
        // The manifest records the leg's own sale, so the departure estimate,
        // the receipt and the arrival ledger all start from the same choice.
        let sale = leg.departureDisposition
        _ = try depart(to: leg.destination, burn: leg.burn, ship: id, offer: leg.offer, cabin: leg.cabin,
                       spareCargo: sale, exactSale: enforceLimits && enforceFloor, in: &state, catalog: catalog)
        guard let flight = state.activeJourney, flight.projectedArrivalFuel >= leg.fuelReserve else {
            throw CommandRejection(.insufficientFuel, "The burn would cut into your fuel reserve.")
        }
        // The approved terms hold for every leg, signed work included: a
        // sale floor the forecast no longer meets stops the departure, so
        // nothing is bought, pumped or signed on terms the captain did not
        // approve. Explicit units were already matched exactly at launch.
        // A hand flight sells nothing on arrival (the captain decides at the
        // berth), so its floor never holds the departure.
        if enforceLimits, enforceFloor, let floor = leg.minimumSpotProceeds {
            let sales = flight.manifest.forecastSales.filter { $0.kind == .spot }
            let expected = Int(clamping: sales.reduce(Int128(0)) { $0 + Int128($1.proceeds) })
            // Signed freight for a later port is never part of the sale.
            guard let vessel = state.player.ownedShips[id] else { throw CommandRejection.arithmetic }
            let onward = vessel.consignments.filter { $0.destination != leg.destination }.reduce(0) { $0 + $1.offer.quantity }
            let complete = sale.units.map { flight.manifest.plannedSale == $0 }
                ?? (flight.manifest.forecastQuantity + onward == flight.manifest.quantity)
            guard complete, expected >= floor else {
                throw CommandRejection(.staleQuote, "Expected spot sales of \(expected) cr no longer cover the selected cargo at your \(floor) cr floor.")
            }
        }
        return loads
    }

    /// Contract delivery precedes this separate, all-or-nothing transaction.
    /// Sell exactly the approved units, never fewer, more or other goods,
    /// and never undo a signed delivery to meet a floor.
    func sellExtras(
        _ leg: ScheduledLeg, ship id: ShipID, in state: inout GameState,
        catalog: GameCatalog, enforceLimits: Bool
    ) throws {
        let ship = try state.dockedShip(id, at: leg.destination)
        guard let floor = leg.minimumSpotProceeds, let offered = leg.offered(from: ship.freeCargo) else { return }
        let before = state.player.credits
        // Signed through freight is never spare cargo.
        let free = ship.freeCargo
        for (item, count) in offered.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            let aboard = free[item, default: 0]
            guard count > 0, aboard >= count else {
                let name = catalog.commodities[item]?.displayName ?? item.rawValue
                throw CommandRejection(.insufficientCargo, "Only \(aboard) of \(count) \(name) aboard to sell.")
            }
            _ = try state.clear(.sell, item, count, at: leg.destination, ship: id, catalog: catalog)
        }
        let sale = state.player.credits - before
        if enforceLimits, sale < floor {
            throw CommandRejection(.staleQuote, "Bids total \(sale) cr, below your \(floor) cr floor.")
        }
    }
}
