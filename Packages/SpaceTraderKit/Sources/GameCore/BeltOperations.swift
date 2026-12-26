import Foundation

extension GameState {
    /// Quote both legs using the actual load, engine, and ship condition.
    /// Local approaches are tug corridors, independent of solar burn windows.
    private func hop(_ ship: ShipState, to site: BeltRegion.Site, catalog: GameCatalog) throws -> (days: Int, fuel: Int) {
        guard let model = catalog.hulls[ship.hull] else { throw CommandRejection.arithmetic }
        let performance = try ship.configuration.performance(
            for: model, payload: catalog.checkedVolume(of: ship), burn: .economy, fuelPenalty: ship.fuelPenalty
        )
        let days = Double(site.travelDays) * (1 + 0.4 * performance.coastBias)
        let burn = Double(site.travelDays + 6) * performance.fuelScale / 4
        guard (1...30).contains(days), (0...10_000).contains(burn) else { throw CommandRejection.arithmetic }
        return (Int(days.rounded()), max(1, Int(burn.rounded())))
    }

    /// Mutate only a speculative copy, also used by the signing command.
    /// Buy missing stores, then pump only the shortfall. Never power a
    /// return leg with the fee due on that same return.
    mutating func prepareBeltShift(sellAtClaim: Bool, catalog: GameCatalog) throws -> BeltShift {
        guard let region = catalog.belt, player.currentStation == region.hub,
              let unitPrice = catalog.stations[region.hub]?.services.propellantUnitPrice,
              let claim = beltClaim(in: catalog), let id = player.activeShip else {
            throw CommandRejection(.wrongStation, "Board a ship at Ceres to take a shift.")
        }
        guard claim.accepting, claim.nextRequest <= currentTime else {
            throw CommandRejection(.offerUnavailable, claim.depleted ? "This cut has run out of payable ore." : "The crew has enough supplies.")
        }
        guard !sellAtClaim || claim.buyerPrice != nil else {
            throw CommandRejection(.offerUnavailable, "The local buyer has left. Review the ore share.")
        }
        let original = try dockedShip(id, at: region.hub)
        func buyMissing(_ item: CommodityID, in state: inout GameState) throws -> Int {
            if original.freeCargo[item, default: 0] > 0 { return 0 }
            return try state.clear(.buy, item, 1, at: region.hub, ship: id, catalog: catalog).total
        }
        let foodBought = try buyMissing(region.food, in: &self)
        let machineBought = try buyMissing(region.machinery, in: &self)
        var inbound = try dockedShip(id, at: region.hub)
        let out = try hop(inbound, to: claim.site, catalog: catalog)
        let food = try inbound.consume(region.food, quantity: 1)
        let machinery = try inbound.consume(region.machinery, quantity: 1)
        if !sellAtClaim {
            guard let size = catalog.commodities[region.ore]?.cargoUnitsPerItem, size > 0,
                  catalog.availableVolume(on: inbound, for: region.ore) / size >= claim.share else {
                throw CommandRejection(.cargoFull, "Leave room for \(claim.share) Iron Ore on the way home.")
            }
            try inbound.load([.init(commodity: region.ore, quantity: claim.share, unitCost: 0)])
        }
        let home = try hop(inbound, to: claim.site, catalog: catalog)
        let fuel = out.fuel + home.fuel
        guard fuel <= original.fuelCapacity else {
            throw CommandRejection(.insufficientFuel, "The tank cannot cover both legs of the shift.")
        }
        let topUp = max(0, fuel - original.fuel)
        if topUp > 0 { try refuel(topUp, at: region.hub, ship: id, catalog: catalog) }
        let handoff = currentTime.addingDays(out.days)
        let loaded = handoff.addingDays(claim.isSlow ? 8 : 3)
        let shift = BeltShift(
            cycle: claim.cycle, name: claim.site.name, hub: region.hub, ship: id, departure: currentTime,
            handoff: handoff, loaded: loaded, arrival: loaded.addingDays(home.days),
            outFuel: out.fuel, homeFuel: home.fuel, fuelRemaining: original.fuel + topUp - fuel,
            fuelPrice: unitPrice, fuelBought: topUp, foodBought: foodBought, machineryBought: machineBought,
            food: food, machinery: machinery, fee: claim.site.fee, oreCount: claim.share, ore: region.ore,
            buyerPrice: sellAtClaim ? claim.buyerPrice : nil
        )
        try shift.validate(region: region, seed: worldSeed ?? 0)
        player.ownedShips[id]?.fuel = shift.fuelRemaining
        player.ownedShips[id]?.fuelPurchasesAtPort = 0
        player.currentStation = nil
        beltFlight = shift
        return shift
    }

    /// Cross the same handoff, load and return boundaries on a tick, a
    /// compressed flight or a cold start. Do not re-price a signed share.
    mutating func flyBelt(_ run: BeltShift, through time: GameTime, catalog: GameCatalog) throws -> BeltReceipt? {
        guard var ship = player.boardedShip, ship.id == run.ship, let region = catalog.belt,
              currentTime <= time, time <= run.arrival else { throw CommandRejection.arithmetic }
        if currentTime < run.handoff, time >= run.handoff {
            try advanceMarkets(to: run.handoff, catalog: catalog)
            let arrival = ledger.voyages.firstIndex { $0.journey.ship == ship.id }
                .flatMap { ledger.voyages[$0].journey.destination == run.hub ? $0 : nil }
            for supply in [run.food, run.machinery] {
                // Provenance is read from the lots, so count before the unit leaves.
                let inbound = arrival.map { unsoldArrival(ledger.voyages[$0], aboard: ship)[supply.commodity, default: 0] } ?? 0
                guard try ship.consume(supply.commodity, quantity: 1) == supply else { throw CommandRejection.arithmetic }
                if let i = arrival, inbound > 0 { ledger.voyages[i].allocateToShift(supply) }
            }
            player.ownedShips[ship.id] = ship
        }
        if currentTime < run.loaded, time >= run.loaded {
            try advanceMarkets(to: run.loaded, catalog: catalog)
            if run.keptOre > 0 {
                try ship.load([.init(commodity: region.ore, quantity: run.keptOre, unitCost: 0)])
                _ = try catalog.checkedVolume(of: ship)
                player.ownedShips[ship.id] = ship
            }
        }
        if time > currentTime { try advanceMarkets(to: time, catalog: catalog) }
        guard time == run.arrival else { return nil }
        let receipt = BeltReceipt(shift: run, vessel: ship.displayName)
        try ledger.recordOtherPaidTrip()
        player.credits = try checkedCredits(Int128(player.credits) + Int128(run.proceeds))
        ledger.cash.deliveries = try checkedCredits(Int128(ledger.cash.deliveries) + Int128(run.fee))
        ledger.cash.spotSales = try checkedCredits(Int128(ledger.cash.spotSales) + Int128(run.proceeds - run.fee))
        try ship.record.captain.add(proceeds: run.proceeds, profit: run.net)
        guard let foodSize = catalog.commodities[region.food]?.cargoUnitsPerItem,
              let gearSize = catalog.commodities[region.machinery]?.cargoUnitsPerItem,
              let oreSize = catalog.commodities[region.ore]?.cargoUnitsPerItem else { throw CommandRejection.arithmetic }
        ship.record.captain.voyages = try checkedCredits(Int128(ship.record.captain.voyages) + 1)
        ship.record.captain.hauled = try checkedCredits(
            Int128(ship.record.captain.hauled) + Int128(foodSize) + Int128(gearSize) + Int128(run.keptOre) * Int128(oreSize)
        )
        ship.condition -= ship.wear(for: .economy, duration: run.arrival.elapsedSeconds - run.departure.elapsedSeconds)
        player.ownedShips[ship.id] = ship
        player.currentStation = run.hub
        beltFlight = nil
        // Through freight that lapsed during the shift is free cargo again.
        releaseLapsedConsignments()
        beltReceipts = [receipt] + beltReceipts.prefix(7)
        // The return is a paid trip that can qualify a letter at the hub.
        if !catalog.stories.isEmpty { try beginCampaigns(catalog: catalog) }
        // A local loop may cross a posting. Returning early never renews
        // the same freight deadline, so the urgent departure is a real choice.
        if let stamp = board.postedAt, currentTime.elapsedSeconds - stamp.elapsedSeconds < FreightBoard.interval {
            board.refreshCalls(in: self)
        } else {
            board = .posted(for: self, catalog: catalog)
        }
        checkWatches(catalog: catalog)
        return receipt
    }
}

extension CoreLoopCommandHandler {
    func signBelt(_ terms: BeltShift, in state: inout GameState, catalog: GameCatalog) throws -> CommandReceipt {
        let plan = try rehearseBelt(sellAtClaim: terms.buyerPrice != nil, from: state, catalog: catalog)
        guard plan.shift == terms else {
            throw CommandRejection(.staleQuote, "The claim or loading costs changed. Review the new shift.")
        }
        state = plan.departed
        return .shiftStarted(terms)
    }

    /// Rehearse settlement with published information only. On an approved
    /// wait the original launch, reserve, hold and spend limits must still fit.
    func rehearseBelt(sellAtClaim: Bool, from state: GameState, catalog: GameCatalog) throws
        -> (shift: BeltShift, departed: GameState, returned: GameState) {
        // A shift is a round trip to the claim. Signed freight is never
        // flown out to the Belt and back on the buyer's time.
        guard state.player.boardedShip?.consignments.isEmpty != false else {
            throw CommandRejection(.invalidState, "Signed freight is aboard. Deliver it or release it at this berth before a Belt shift.")
        }
        var departure = state
        let shift = try departure.prepareBeltShift(sellAtClaim: sellAtClaim, catalog: catalog)
        var known = catalog
        known.stories = []
        var returned = departure
        _ = try returned.advanceTravel(to: shift.arrival, catalog: known)
        if let orders = state.orders.active {
            guard let leg = orders.leg, leg.origin == shift.hub, leg.departure >= shift.arrival else {
                throw CommandRejection(.deadlineMissed, "This shift conflicts with your active orders.")
            }
            var ready = returned
            try ready.advanceDock(to: leg.departure, catalog: known)
            do {
                try dispatch(leg, ship: shift.ship, in: &ready, catalog: known, enforceLimits: true)
            } catch let issue as CommandRejection {
                throw CommandRejection(issue.reason, "Your scheduled departure would fail. " + issue.message)
            }
        }
        return (shift, departure, returned)
    }
}
