import Foundation

/// Execute against a value copy, including ledger updates. Even overflow after
/// an earlier step of a compound operation rejects the whole command.
func transaction(
    from state: GameState, _ action: (inout GameState) throws -> CommandReceipt
) -> CommandTransition {
    var copy = state
    do {
        let receipt = try action(&copy)
        return CommandTransition(state: copy, result: .accepted(receipt))
    } catch {
        return CommandTransition(state: state, result: .rejected((error as? CommandRejection) ?? .arithmetic))
    }
}

extension OrderQuote {
    var receipt: CommandReceipt {
        switch side {
        case .buy: .bought(commodity: commodity, quantity: quantity, totalCredits: total)
        case .sell: .sold(commodity: commodity, quantity: quantity, totalCredits: total)
        }
    }
}

extension GameState {
    /// Execute the entire order on a value copy. A preview also checks lot
    /// costs, cumulative cash totals and any open arrival receipt.
    public func orderQuote(
        _ side: OrderSide, commodity: CommodityID, quantity: Int,
        station: StationID, ship shipID: ShipID, catalog: GameCatalog
    ) throws -> OrderQuote {
        var copy = self
        return try copy.clear(side, commodity, quantity, at: station, ship: shipID, catalog: catalog)
    }

    /// `book`, when given, must be this state's own
    /// `pricing(at: station, for: commodity)`; it saves pricing again.
    mutating func clear(
        _ side: OrderSide, _ commodity: CommodityID, _ quantity: Int,
        at station: StationID, ship shipID: ShipID, catalog: GameCatalog, book: MarketPricing? = nil
    ) throws -> OrderQuote {
        let filled = try filling(side, commodity, quantity, at: station, ship: shipID, catalog: catalog, book: book)
        var ship = filled.ship
        let order = filled.order
        switch side {
        case .buy:
            player.credits -= order.total
            ledger.cash.stockBought = try checkedCredits(Int128(ledger.cash.stockBought) + Int128(order.total))
            markets[station]?.listings[commodity]?.stockMilli -= quantity * 1_000
            if catalog.settlements[station]?.recipe.input == commodity {
                markets[station]?.settlement?.scheduleReview(at: currentTime)
            }
        case .sell:
            try attributeToArrival(commodity, quantity: quantity, ship: &ship, order: order, catalog: catalog)
            _ = try ship.consume(commodity, quantity: quantity)
            player.credits = try checkedCredits(Int128(player.credits) + Int128(order.total))
            ledger.cash.spotSales = try checkedCredits(Int128(ledger.cash.spotSales) + Int128(order.total))
            markets[station]?.listings[commodity]?.stockMilli += quantity * 1_000
            if catalog.settlements[station]?.recipe.output == commodity {
                markets[station]?.settlement?.scheduleReview(at: currentTime)
            }
        }
        player.ownedShips[shipID] = ship
        return order
    }

    /// Every check `clear` makes, in its order, before it changes the
    /// state: the order it fills and the ship it fills it into. A buy is
    /// already loaded aboard that ship and checked against the wallet; a
    /// sale's units are still aboard. `book`, when given, must be this
    /// state's own `pricing(at: station, for: commodity)`.
    private func filling(
        _ side: OrderSide, _ commodity: CommodityID, _ quantity: Int,
        at station: StationID, ship shipID: ShipID, catalog: GameCatalog, book known: MarketPricing?
    ) throws -> (ship: ShipState, order: OrderQuote) {
        guard quantity > 0 else { throw CommandRejection(.invalidQuantity, "Choose at least one item.") }
        guard var ship = player.ownedShips[shipID], player.activeShip == shipID, ship.berth == nil else {
            throw CommandRejection(.unknownShip, "This ship is unavailable.")
        }
        guard let item = catalog.commodities[commodity] else {
            throw CommandRejection(.unknownCommodity, "Unknown cargo.")
        }
        guard ship.id == shipID, item.id == commodity, item.cargoUnitsPerItem > 0, player.credits >= 0 else {
            throw CommandRejection(.invalidState, "Invalid cargo or account data.")
        }
        guard !isTravelling else { throw CommandRejection(.shipInTransit, "The hold is sealed in transit.") }
        guard player.currentStation == station else {
            throw CommandRejection(.wrongStation, "Dock at this port to trade.")
        }
        _ = try catalog.checkedVolume(of: ship)
        guard let orderSize = Int(exactly: Int128(quantity) * Int128(item.cargoUnitsPerItem)) else {
            throw CommandRejection(.invalidQuantity, "This load is too large.")
        }
        let book = try known ?? pricing(at: station, for: commodity, catalog: catalog)
        if side == .buy {
            guard quantity <= book.listing.stock else {
                throw CommandRejection(.insufficientStock, "Only \(book.listing.stock) available at this port.")
            }
            let available = catalog.availableVolume(on: ship, for: commodity)
            if let storage = item.storage, orderSize > available {
                let reason = catalog.storage(of: ship.configuration.bay) == storage
                    ? "Only \(available) compatible tank units free. General racks cannot hold liquid gas."
                    : "\(item.displayName) requires \(storage.title.lowercased()) tanks. Look for a gas carrier."
                throw CommandRejection(.cargoFull, reason)
            }
            guard orderSize <= available else {
                throw CommandRejection(.cargoFull, "Free \(holdUnits(orderSize - available)) to load this order.")
            }
        } else if ship.freeCargo[commodity, default: 0] < quantity {
            let signed = ship.cargo[commodity, default: 0] - ship.freeCargo[commodity, default: 0]
            let ports = Set(ship.consignments.filter { $0.offer.commodity == commodity }.map(\.destination))
                .compactMap { catalog.stations[$0]?.displayName }.sorted()
            let buyer = ports.isEmpty ? "for delivery" : "for " + ports.joined(separator: " and ")
            throw CommandRejection(.insufficientCargo, signed >= quantity || ship.cargo[commodity, default: 0] >= quantity
                ? "\(signed) aboard \(signed == 1 ? "is" : "are") signed \(buyer) and can’t be sold here."
                : "There are fewer items in the hold than this order needs.")
        }
        let order = try book.order(side, commodity: commodity, quantity: quantity)
        if side == .buy {
            guard player.credits >= order.total else {
                throw CommandRejection(.insufficientCredits, "Need \(order.total - player.credits) more credits for this load.")
            }
            try ship.load(order.lots)
            _ = try catalog.checkedVolume(of: ship)
        }
        return (ship, order)
    }

    /// Whether `orderQuote` would quote this buy, without copying the
    /// state: `filling`'s checks on `book`, then the one check `clear` makes
    /// once it starts writing, the ledger's running total. Nothing else in
    /// a buy can refuse it.
    func quotesBuy(_ commodity: CommodityID, _ quantity: Int, at station: StationID, ship shipID: ShipID,
                   catalog: GameCatalog, book: MarketPricing) -> Bool {
        guard let filled = try? filling(.buy, commodity, quantity, at: station, ship: shipID, catalog: catalog, book: book)
        else { return false }
        return (try? checkedCredits(Int128(ledger.cash.stockBought) + Int128(filled.order.total))) != nil
    }

    /// Returns the largest affordable, storable order. Each comparison uses
    /// the same full marginal quote as the eventual buy or sell command.
    public func maximumOrder(_ side: OrderSide, for commodity: CommodityID, catalog: GameCatalog) -> Int {
        guard let station = player.currentStation, let ship = player.boardedShip,
              let item = catalog.commodities[commodity], item.cargoUnitsPerItem > 0,
              let book = try? pricing(at: station, for: commodity, catalog: catalog),
              !isTravelling else { return 0 }
        var lower = 0
        var upper = side == .buy
            ? min(book.listing.stock, catalog.availableVolume(on: ship, for: commodity) / item.cargoUnitsPerItem)
            : min(book.warehouseRoom, ship.freeCargo[commodity, default: 0])
        while lower < upper {
            let count = lower + (upper - lower + 1) / 2
            // A buy probe prices with `book`, this state's own: every probe
            // starts from this same state, so it reads the same market.
            let quotes = side == .buy
                ? quotesBuy(commodity, count, at: station, ship: ship.id, catalog: catalog, book: book)
                : (try? orderQuote(side, commodity: commodity, quantity: count, station: station, ship: ship.id, catalog: catalog)) != nil
            if quotes {
                lower = count
            } else {
                upper = count - 1
            }
        }
        return lower
    }

    /// Items bought at the new port never inflate the last trip's income,
    /// even when one sale spans both the old and freshly purchased lots.
    mutating func attributeToArrival(
        _ id: CommodityID, quantity: Int, ship: inout ShipState, order: OrderQuote? = nil, catalog: GameCatalog
    ) throws {
        guard let index = ledger.voyages.firstIndex(where: { $0.journey.ship == ship.id }),
              ledger.voyages[index].journey.destination == player.currentStation else { return }
        let arrival = ledger.voyages[index]
        let count = min(quantity, unsoldArrival(arrival, aboard: ship)[id, default: 0])
        guard count > 0 else { return }
        let basis = try ship.basis(of: id, quantity: count)
        var proceeds = 0, needed = count
        for lot in order?.lots ?? [] where needed > 0 {
            let units = min(needed, lot.quantity)
            proceeds = try checkedCredits(Int128(proceeds) + Int128(units) * Int128(lot.unitCost))
            needed -= units
        }
        try ledger.voyages[index].record(CargoSale(
            basis: basis, proceeds: proceeds, kind: order == nil ? .surrender : .spot
        ))
        // The first paid sale of inbound cargo earns one trip. A signed job
        // was counted at docking, even if it brought spare lots for resale.
        if proceeds > 0, let before = markets[arrival.journey.destination] {
            recordImport(id, units: count, on: arrival.journey, before: before, catalog: catalog)
        }
        if proceeds > 0, arrival.proceeds == 0, !arrival.manifest.sponsored {
            try ledger.recordOtherPaidTrip()
            // A new trip can qualify a letter. Open it at the sale itself so
            // a captain, an order and an offline advance agree on the second.
            if !catalog.stories.isEmpty { try beginCampaigns(catalog: catalog) }
        }
        try ship.record.captain.add(proceeds: proceeds, profit: proceeds - basis.cost)
    }

    mutating func sellRemainder(of id: JourneyID, accepting quote: [CargoSale]?, after settled: Int? = nil,
                                catalog: GameCatalog) throws -> CommandReceipt {
        guard !isTravelling, let last = dockedReceipt, last.journey.id == id,
              let station = player.currentStation, station == last.journey.destination else {
            throw CommandRejection(.wrongStation, "This voyage is no longer at the dock.")
        }
        // A quote names the exact units, lots and proceeds the captain
        // approved at one point in this arrival's sales. Check its shape
        // before any arithmetic, then require the same progress and the
        // same live quote. Nothing is resized: any difference rejects it.
        var selection: CargoDisposal?
        if let quote {
            guard !quote.isEmpty, quote.count <= catalog.commodities.count,
                  Set(quote.map(\.basis.commodity)).count == quote.count,
                  quote.allSatisfy({ $0.kind == .spot && $0.basis.quantity > 0 && $0.proceeds >= 0 && $0.basis.cost >= 0 }) else {
                throw CommandRejection(.invalidQuantity, "Choose at least one unit of each good to sell, once.")
            }
            guard let settled, settled == last.settledUnits else {
                throw CommandRejection(.staleQuote, "This arrival's cargo changed since the quote. Check the new quantities and offer.")
            }
            selection = CargoDisposal(selling: Dictionary(uniqueKeysWithValues: quote.map { ($0.basis.commodity, $0.basis.quantity) }))
        }
        let bids = try arrivalBids(selecting: selection, catalog: catalog)
        if let quote, bids != quote.sorted(by: { $0.basis.commodity.rawValue < $1.basis.commodity.rawValue }) {
            throw CommandRejection(.staleQuote, "The warehouse bid changed. Check the new quantities and offer.")
        }
        var sold = 0, amount = 0
        for bid in bids {
            let order = try clear(.sell, bid.basis.commodity, bid.basis.quantity,
                                  at: station, ship: last.journey.ship, catalog: catalog)
            sold += bid.basis.quantity
            amount = try checkedCredits(Int128(amount) + Int128(order.total))
        }
        guard sold > 0 else { throw CommandRejection(.warehouseFull, "No remaining cargo can clear at this dock.") }
        return .soldManifest(journey: id, quantity: sold, totalCredits: amount)
    }
}

public struct TradingCommandHandler: GameCommandHandling {
    public init() {}

    public func transition(for command: GameCommand, from state: GameState, catalog: GameCatalog) -> CommandTransition {
        switch command {
        case .buy(let commodity, let quantity, let station, let ship):
            return transaction(from: state) { try $0.clear(.buy, commodity, quantity, at: station, ship: ship, catalog: catalog).receipt }
        case .sell(let commodity, let quantity, let station, let ship):
            return transaction(from: state) { try $0.clear(.sell, commodity, quantity, at: station, ship: ship, catalog: catalog).receipt }
        default:
            return FoundationCommandHandler().transition(for: command, from: state, catalog: catalog)
        }
    }
}
