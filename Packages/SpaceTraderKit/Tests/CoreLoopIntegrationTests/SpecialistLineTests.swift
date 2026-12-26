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
