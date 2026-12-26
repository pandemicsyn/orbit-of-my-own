import GameContent
@testable import GameCore
import OrbitalMechanics
import Testing

private let navigation = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

private extension OrderTestRun {
    static func atDealer(_ id: ShipHullID, system: ShipSystem? = nil) throws -> Self {
        var game = try Self(sellSpare: false, seed: 31)
        let hull = try #require(game.catalog.hulls[id])
        let station = try #require(hull.dealers.first)
        game.state.player.currentStation = station
        // Match the licensed earnings survey’s operating budget and balance the cash ledger.
        game.state.ledger.cash.spotSales += 20_000 - game.state.player.credits
        game.state.player.credits = 20_000
        var ship = hull.stockShip(id: game.ship, serial: 1).configured(system: system)
        ship.fuel = ship.fuelCapacity
        game.state.player.ownedShips[game.ship] = ship
        game.state.board = .posted(for: game.state, catalog: game.catalog)
        return game
    }

    mutating func flyLine(_ id: FreightLaneID, profiles: [BurnProfile] = BurnProfile.allCases) throws {
        let desk = FreightDesk(state: state, catalog: catalog, planner: navigation, windows: false, profiles: profiles)
        let load = try #require(desk.jobs.first { $0.offer.lane.id == id }?.best, "\(id)")
        let offer = try #require(load.offer)
        #expect(load.affordable)
        #expect(catalog.takesMarketRate(offer.lane) == (offer.lane.passenger == nil))
        #expect(LoadScope.ordinary(offer, catalog: catalog) == (offer.lane.passenger == nil))
        for buy in load.purchases {
            try send(.buy(commodity: buy.commodity, quantity: buy.quantity, station: offer.origin, ship: ship))
        }
        if load.forecast.fuelToBuy > 0 {
            try send(.refuel(units: load.forecast.fuelToBuy, station: offer.origin, ship: ship))
        }
        try send(.signAndDepart(offer: offer.id, burnProfile: load.forecast.quote.burnProfile, ship: ship))
        try send(.advanceTime(to: try #require(state.activeJourney).arrivesAt))
        let receipt = try #require(state.ledger.latest)
        #expect(receipt.deliveredContract && receipt.realizedNet > 0)
        #expect(receipt.realizedNet == load.forecast.net)
        #expect(receipt.passengerFare == (offer.lane.passenger?.fare ?? 0))
    }
}

struct SpecialistLineTests {
    @Test(arguments: [0, 90, 365, 720]) func stockRoundTrips(_ offset: Int) throws {
        let routes: [(ShipHullID, FreightLaneID, FreightLaneID)] = [
            (.shrike, "express.dialysis", "express.patents"),
            (.shrike, "express.permits", "express.deeds"),
            (.bastion, "line.hoists", "line.conductors"),
            (.bastion, "line.controls", "line.wafers"),
            (.albatross, "packet.pumps", "packet.records"),
            (.albatross, "packet.dispatches", "packet.processors")
        ]
        for (hull, out, back) in routes {
            var game = try OrderTestRun.atDealer(hull)
            if offset > 0 { try game.send(.advanceTime(to: game.now.addingDays(offset))) }
            let dealer = game.state.player.currentStation
            try game.flyLine(out)
            try game.flyLine(back)
            #expect(game.state.player.currentStation == dealer)
        }
    }

    @Test func clinicBonusDependsOnBurnAndDepartureDate() throws {
        var slow = try OrderTestRun.atDealer(.shrike)
        try slow.flyLine("express.dialysis", profiles: [.economy])
        let economy = try #require(slow.state.ledger.latest)
        let clinic = try #require(economy.manifest.contract)
        #expect(economy.contractPayment == clinic.lane.payment)


        for offset in [0, 90] {
            var game = try OrderTestRun.atDealer(.shrike)
            if offset > 0 { try game.send(.advanceTime(to: game.now.addingDays(offset))) }
            try game.flyLine("express.dialysis", profiles: [.express])
            let receipt = try #require(game.state.ledger.latest)
            let job = try #require(receipt.manifest.contract)
            let bonus = offset == 0 ? job.lane.earlyBonus : job.lane.priorityBonus
            #expect(receipt.contractPayment == job.lane.payment + bonus)
        }
    }

    @Test(arguments: [0, 90, 365, 720]) func conversionsEarnOnTheReturnAsWellAsTheOutboundLeg(_ offset: Int) throws {
        let routes: [(ShipHullID, ShipSystem, FreightLaneID, FreightLaneID)] = [
            (.shrike, .horizon, "express.permits", "express.deeds"),
            (.albatross, .sunfoil, "packet.dispatches", "packet.processors"),
            (.shrike, .salon, "express.board", "express.school"),
            (.bastion, .coldDeck, "line.batteries", "line.harvest"),
            (.bastion, .highBay, "line.grid", "line.rations"),
            (.albatross, .salon, "packet.envoy", "packet.accord")
        ]
        for (hull, system, out, back) in routes {
            var game = try OrderTestRun.atDealer(hull, system: system)
            if offset > 0 { try game.send(.advanceTime(to: game.now.addingDays(offset))) }
            try game.flyLine(out)
            try game.flyLine(back)
        }
    }

    @Test func stockCertificationsDistinguishShipsWithEnoughSpace() throws {
        let catalog = GameContent.newCareer.catalog
        func carries(_ id: ShipHullID, _ lane: FreightLaneID) throws -> Bool {
            let hull = try #require(catalog.hulls[id])
            let request = try #require(catalog.freightLanes.first { $0.id == lane })
            let ship = hull.stockShip(id: .init(rawValue: "survey.stock"), serial: 1)
            return catalog.canHaul(request, on: ship)
        }
        #expect(try !carries(.init(rawValue: "hull.swift"), "express.patents"))
        #expect(try !carries(.shrike, "express.board"))
        #expect(try !carries(.albatross, "packet.envoy"))
        #expect(try !carries(.bastion, "line.harvest"))
        #expect(try !carries(.shrike, "packet.records"))
        #expect(try carries(.albatross, "express.patents"))
        #expect(try !carries(.init(rawValue: "hull.gantry"), "line.hoists"))
        #expect(try !carries(.bastion, "crusher-relining"))
    }

    @Test(arguments: [0, 360, 365])
    func theBastionCanFlyTheQuotedOrderInEitherSeason(_ offset: Int) throws {
        var game = try OrderTestRun.atDealer(.bastion)
        if offset > 0 { try game.send(.advanceTime(to: game.now.addingDays(offset))) }
        let load = try #require(game.state.board.offers.first { $0.lane.id == "line.hoists" })
        let start = game.now
        let plan = try #require(game.state.twoBuyerPlan(for: load, catalog: game.catalog, planner: navigation))
        // The best order can change even five days apart. Use the posted
        // deadlines, including their age. Selecting the hoists on the board
        // must not force their buyer to be first.
        let expected: [FreightLaneID] = offset == 360 ? ["line.controls", "line.hoists"] : ["line.hoists", "line.controls"]
        #expect(plan.drops.map(\.offer.lane.id) == expected)
        #expect(plan.load == 160 && plan.capacity == plan.load)
        #expect(plan.combined.net > plan.single.net && plan.combined.seconds > plan.single.seconds)
        try game.send(.editVoyagePlan(plan.itinerary, ship: game.ship, revision: 0))
        var net = 0, fuel = 0
        for (index, drop) in plan.drops.enumerated() {
            let saved = try #require(game.state.voyagePlan(for: game.ship))
            try game.send(.flyVoyagePlan(ship: game.ship, revision: saved.revision))
            let journey = try #require(game.state.activeJourney)
            #expect(drop.margin >= 0 && journey.arrivesAt.elapsedSeconds + drop.margin == drop.offer.dueAt.elapsedSeconds)
            try game.send(.advanceTime(to: journey.arrivesAt))
            let receipt = try #require(game.state.ledger.latest)
            #expect(receipt.deliveryPayment == drop.payment)
            #expect(game.state.consignments.map(\.offer.lane.id) == Array(expected.dropFirst(index + 1)))
            net += receipt.realizedNet
            fuel += receipt.manifest.fuelValue
        }
        #expect(net == plan.combined.net && fuel == plan.combined.fuel)
        let elapsed = game.now.elapsedSeconds - start.elapsedSeconds
        #expect(elapsed == plan.combined.seconds)
        #expect(plan.combined.ratePerDay == Double(net) * 86_400 / Double(elapsed))
    }

    @Test func sunfoilSavingsMatchTwoActualFlightsWithTheSameLoad() throws {
        var stock = try OrderTestRun.atDealer(.albatross)
        stock.state.player.credits += 220_000
        stock.state.ledger.cash.spotSales += 220_000
        let offer = try #require(stock.state.board.offers.first { $0.lane.id == "packet.dispatches" })
        let install = try stock.state.outfitQuote(.init(system: .sunfoil), for: stock.ship, catalog: stock.catalog)
        let pair = try #require(stock.state.refitRoute(
            from: offer.origin, to: offer.destination, loading: offer.commodity, burn: .economy,
            before: install.ship, after: install.refitted, catalog: stock.catalog, planner: navigation
        ).matched)
        var sail = stock
        try sail.send(.install(install))
        let paid = stock.state.player.credits - sail.state.player.credits
        #expect(paid == pair.installation && paid == install.cost)
        #expect(pair.current.quantity == pair.proposed.quantity)
        func fly(_ game: inout OrderTestRun) throws -> VoyageReceipt {
            try game.send(.buy(commodity: offer.commodity, quantity: pair.current.quantity, station: offer.origin, ship: game.ship))
            try game.send(.depart(destination: offer.destination, burnProfile: .economy, ship: game.ship))
            let arriving = try #require(game.state.activeJourney).arrivesAt
            try game.send(.advanceTime(to: arriving))
            return try #require(game.state.ledger.latest)
        }
        let before = try fly(&stock)
        let after = try fly(&sail)
        let saving = before.manifest.fuelValue - after.manifest.fuelValue
        #expect(saving == pair.savings && saving > 0)
        #expect(sail.now > stock.now)
        #expect(sail.now.elapsedSeconds - stock.now.elapsedSeconds == pair.secondsChange)
        let flights = try #require(pair.flights)
        #expect((flights - 1) * saving < paid && flights * saving >= paid)
    }

    @Test func twoBuyersShareOneFullDeckAndPayAtSeparateStops() throws {
        var game = try OrderTestRun.atDealer(.bastion)
        var jobs: [Consignment] = []
        for id: FreightLaneID in ["line.hoists", "line.controls"] {
            let offer = try #require(game.state.board.offers.first { $0.lane.id == id })
            try game.send(.buy(commodity: offer.commodity, quantity: offer.quantity, station: offer.origin, ship: game.ship))
            let signed = try game.state.consign(offer.id, ship: game.ship, catalog: game.catalog)
            jobs.append(signed)
        }
        #expect(game.state.consignments.count == 2)
        let loaded = try #require(game.state.player.boardedShip)
        #expect(game.catalog.availableVolume(on: loaded) == 0)
        for (index, job) in jobs.enumerated() {
            let quote = try navigation.quote(destination: job.destination, burnProfile: .economy, ship: game.ship,
                                             state: game.state, catalog: game.catalog)
            let ship = try #require(game.state.player.boardedShip)
            if quote.fuelRequired > ship.fuel {
                try game.send(.refuel(units: quote.fuelRequired - ship.fuel,
                                      station: try #require(game.state.player.currentStation), ship: game.ship))
            }
            try game.send(.depart(destination: job.destination, burnProfile: .economy, ship: game.ship))
            try game.send(.advanceTime(to: try #require(game.state.activeJourney).arrivesAt))
            let receipt = try #require(game.state.ledger.latest)
            #expect(receipt.throughPayment == job.offer.payout(at: game.now))
            #expect(receipt.realizedNet > 0)
            #expect(game.state.consignments.map(\.id) == jobs.dropFirst(index + 1).map(\.id))
            #expect(game.state.outcome(of: job.id)?.payment == receipt.throughPayment)
        }
        try game.flyLine("line.wafers")
    }
}

extension SpecialistLineTests {
    @Test func paidChartersReturnIndependently() throws {
        let routes: [(ShipHullID, FreightLaneID, FreightLaneID, Int)] = [
            (.shrike, "express.board", "express.school", 210),
            (.albatross, "packet.envoy", "packet.accord", 360)
        ]
        for (hull, out, back, days) in routes {
            var game = try OrderTestRun.atDealer(hull, system: .salon)
            let lane = try #require(game.catalog.freightLanes.first { $0.id == out })
            #expect(game.state.ledger.lastCharterPayment == nil)
            #expect(game.catalog.freightLanes.filter { $0.minimumRepostDays != nil }.count == 4)
            #expect(game.catalog.freightLanes.first { $0.id == back }?.minimumRepostDays == days)
            try game.flyLine(out)
            let paid = game.now
            #expect(game.state.nextReturningCharter(in: game.catalog) == nil)
            try game.flyLine(back)
            #expect(game.state.ledger.lastCharterPayment == [out.rawValue: paid, back.rawValue: game.now])
            #expect(game.state.freightHistory == nil)
            #expect(!game.state.board.offers.contains { $0.lane.id == out })
            let eligible = paid.addingDays(days)
            let hint = try #require(game.state.nextReturningCharter(in: game.catalog))
            #expect(hint.name == lane.passenger?.name && hint.eligible == eligible)

            var legacy = game.state
            legacy.ledger.lastCharterPayment = nil
            let unrestricted = FreightBoard.posted(for: legacy, catalog: game.catalog)
            #expect(unrestricted.offers.contains { $0.lane.id == out })
            #expect(unrestricted.offers.filter { $0.lane.id != out } == game.state.board.offers)
            var stock = game.state
            stock.player.ownedShips[game.ship] = game.catalog.hulls[hull]?.stockShip(id: game.ship, serial: 2)
            #expect(stock.nextReturningCharter(in: game.catalog) == nil)
            #expect(FreightBoard.posted(for: stock, catalog: game.catalog) == game.state.board)

            let receipt = try #require(game.state.ledger.latest)
            for _ in 0..<12 { game.state.ledger.add(receipt, owned: [game.ship]) }
            #expect(!game.state.ledger.voyages.contains { $0.manifest.contract?.lane.id == out })
            game.state = try game.sleep(eligible.elapsedSeconds - game.now.elapsedSeconds - 1).state
            #expect(game.now.elapsedSeconds == eligible.elapsedSeconds - 1)
            #expect(game.state.charterReturn(for: lane) == eligible)
            #expect(!FreightBoard.posted(for: game.state, catalog: game.catalog).offers.contains { $0.lane.id == out })
            try game.send(.advanceTime(to: eligible))
            #expect(game.state.nextReturningCharter(in: game.catalog) == nil)
            #expect(FreightBoard.posted(for: game.state, catalog: game.catalog).offers.contains { $0.lane.id == out })
            let rule = try #require(game.catalog.stations[lane.destination]?.marketRules[lane.commodity])
            game.state.markets[lane.destination]?.listings[lane.commodity]?.stockMilli = rule.storageCapacity * 1_000
            #expect(!FreightBoard.posted(for: game.state, catalog: game.catalog).offers.contains { $0.lane.id == out })
        }
    }

    @Test func existingBoardAndSignedCharterSurvivePolicyChange() throws {
        var game = try OrderTestRun.atDealer(.shrike, system: .salon)
        let index = try #require(game.catalog.freightLanes.firstIndex { $0.id == "express.board" })
        game.catalog.freightLanes[index].minimumRepostDays = nil
        game.state.board = .posted(for: game.state, catalog: game.catalog)
        let board = game.state.board
        game.catalog.freightLanes[index].minimumRepostDays = 210
        game.state = try game.sleep(0).state
        #expect(game.state.board == board)
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: navigation, windows: false)
        let load = try #require(desk.jobs.first { $0.offer.lane.id == "express.board" }?.best)
        let offer = try #require(load.offer)
        for buy in load.purchases {
            try game.send(.buy(commodity: buy.commodity, quantity: buy.quantity, station: offer.origin, ship: game.ship))
        }
        try game.send(.signAndDepart(offer: offer.id, burnProfile: load.forecast.quote.burnProfile, ship: game.ship))
        let arrival = try #require(game.state.activeJourney?.arrivesAt)
        #expect(game.state.ledger.lastCharterPayment == nil)
        game.catalog.freightLanes[index].minimumRepostDays = 211
        game.state = try game.sleep(0).state
        #expect(game.state.activeJourney?.manifest.contract == offer)
        game.state = try game.sleep(86_400).state
        #expect(game.state.ledger.lastCharterPayment == ["express.board": arrival])
        #expect(game.state.ledger.latest?.contractPayment == offer.payout(at: arrival))
        game.catalog.freightLanes[index].minimumRepostDays = nil
        #expect(try game.sleep(0).state.ledger.lastCharterPayment == nil)
        game.catalog.freightLanes.remove(at: index)
        #expect(try game.sleep(0).state.ledger.lastCharterPayment == nil)
    }

    @Test func invalidCharterPoliciesAndHistory() throws {
        var game = try OrderTestRun.atDealer(.shrike, system: .salon)
        for (id, days) in [("express.board", 0), ("express.board", -1), ("express.board", Int.max), ("express.dialysis", 210)] {
            var catalog = game.catalog
            let i = try #require(catalog.freightLanes.firstIndex { $0.id.rawValue == id })
            catalog.freightLanes[i].minimumRepostDays = days
            #expect(throws: CommandRejection.self) { try catalog.validateFreight() }
        }
        try game.flyLine("express.board")
        for (key, date) in [("express.board", game.now.addingDays(1)), ("express.board", GameTime(elapsedSeconds: -1)),
                            ("express.dialysis", game.now), ("express.school", game.now)] {
            game.state.ledger.lastCharterPayment = [key: date]
            #expect(throws: CommandRejection.self) { try game.state.restored(in: game.catalog) }
        }
        let lane = try #require(game.catalog.freightLanes.first { $0.id == "express.board" })
        game.state.ledger.lastCharterPayment = ["express.board": GameTime(elapsedSeconds: .max - 1)]
        #expect(game.state.charterReturn(for: lane)?.elapsedSeconds == .max)
    }
}
