import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let water = CommodityID(rawValue: "commodity.water")
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let coolant = FreightLaneID(rawValue: "quiet.coolant")
private let mule = ShipHullID(rawValue: "hull.mule")

/// Market pressure and signed through freight: what counts, when, and
/// what a later release or reload may never change.
private extension OrderTestRun {
    /// Seed 31, the young captain's Pipit at Ceres on day 12. Six water for
    /// Quiet Works at Vesta, due day 190.
    static func pipit() throws -> OrderTestRun {
        try OrderTestRun(sellSpare: false, origin: .ownName, seed: 31)
    }

    var boarded: ShipState { state.player.ownedShips[ship]! }

    func job(_ lane: FreightLaneID) throws -> FreightOffer {
        try #require(state.board.offers.first { $0.lane.id == lane && $0.commission == nil && $0.eventID == nil })
    }

    func units(_ key: String, route: Bool = false) -> Int {
        guard let rules = catalog.freightDemand, let history = state.freightHistory else { return 0 }
        return route ? history.route(key, at: now, rules: rules) : history.buyer(key, at: now, rules: rules)
    }

    var vestaWater: Int { units(FreightHistory.buyer(vesta, water)) }
    func runs(_ a: StationID, _ b: StationID) -> Int { units(FreightHistory.route(a, b), route: true) }

    /// Buy what is missing and sign the posting at Ceres.
    @discardableResult
    mutating func sign(_ offer: FreightOffer) throws -> Consignment {
        let missing = offer.quantity - boarded.freeCargo[water, default: 0]
        if missing > 0 { try send(.buy(commodity: water, quantity: missing, station: ceres, ship: ship)) }
        return try state.consign(offer.id, ship: ship, catalog: catalog)
    }

    mutating func fly(to destination: StationID) throws -> ActiveJourney {
        let quote = try planner.quote(destination: destination, burnProfile: .economy, ship: ship, state: state, catalog: catalog)
        let missing = quote.fuelRequired - boarded.fuel
        if missing > 0 {
            try send(.refuel(units: missing, station: try #require(state.player.currentStation), ship: ship))
        }
        try send(.depart(destination: destination, burnProfile: .economy, ship: ship))
        return try #require(state.activeJourney)
    }

    /// A public party to Mars if the gate has one, so passengers ride along.
    mutating func flyToMarsWithPassengers() throws -> ActiveJourney {
        let desk = PassengerDesk(state: state, catalog: catalog, planner: planner)
        if let plan = desk.departures.first(where: { $0.offer.id == mars })?.now, let booking = plan.cabin {
            try send(.carryPassengers(booking, burn: plan.forecast.quote.burnProfile,
                                      maximumFuelCost: max(1, plan.forecast.topUpCost), ship: ship))
            return try #require(state.activeJourney)
        }
        return try fly(to: mars)
    }

    mutating func land() throws {
        let flight = try #require(state.activeJourney)
        try send(.advanceTime(to: flight.arrivesAt))
        #expect(state.activeJourney == nil && state.player.currentStation == flight.destination)
    }

    func reloaded(in other: GameCatalog? = nil) throws -> GameState {
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
        let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved))
        #expect(copy == saved)
        return try copy.state.restored(in: other ?? catalog)
    }

    /// The same buyer reports a recent load from Ceres, and the board is
    /// posted again at this instant, so the coolant job carries a discount.
    mutating func postWithRecentSupply() throws {
        try #require(catalog.freightDemand != nil)
        state.recordPublicDeliveries([try job(coolant)], catalog: catalog)
        state.board = .posted(for: state, catalog: catalog)
    }
}

struct ThroughFreightMarketTests {
    /// Through freight is one load for its buyer and one run on its posted
    /// lane, recorded once when the buyer pays. The layover, the guests
    /// riding along, reloads and later ticks record nothing.
    @Test func throughFreightCountsOnceAtItsBuyerAndNeverAtALayover() throws {
        var game = try OrderTestRun.pipit()
        let job = try game.job(coolant)
        let signed = try game.sign(job)
        #expect(game.state.freightHistory == nil)

        let outbound = try game.flyToMarsWithPassengers()
        #expect(try game.reloaded() == game.state)
        try game.land()
        #expect(game.state.ledger.latest?.journey.id == outbound.id)
        #expect(game.state.freightHistory == nil, "A layover is not a delivery")
        #expect(try game.reloaded() == game.state)
        try game.send(.advanceTime(to: game.now.addingDays(3)))
        #expect(game.state.freightHistory == nil)

        let final = try game.fly(to: vesta)
        #expect(try game.reloaded() == game.state)
        try game.land()
        let receipt = try #require(game.state.ledger.latest)
        #expect(receipt.journey.id == final.id && receipt.throughDeliveries.map(\.id) == [signed.id])
        #expect(game.vestaWater == 1_000)
        #expect(game.runs(ceres, vesta) == 1_000)
        #expect(game.runs(ceres, mars) == 0 && game.runs(mars, vesta) == 0)
        // Reloading or running the clock never records it again.
        let recorded = game.state.freightHistory
        #expect(try game.reloaded() == game.state)
        try game.send(.advanceTime(to: game.now.addingDays(1)))
        #expect(game.state.freightHistory == recorded)
        let offline = try game.sleep(86_400)
        #expect(offline.state.freightHistory == recorded)
    }

    /// Two postings for one buyer flown together are two loads, but the
    /// crossing is one run on their shared lane.
    @Test func eachPaidJobToOneBuyerIsALoadButOneCrossingIsOneRun() throws {
        var game = try OrderTestRun.pipit()
        let model = try #require(game.catalog.hulls[mule])
        game.state.player.ownedShips[game.ship] = model.stockShip(id: game.ship, serial: 1)
        game.state.board = .posted(for: game.state, catalog: game.catalog)
        let first = try game.job(coolant)
        // An identical posting from an hour earlier, still open.
        let earlier = GameTime(elapsedSeconds: first.postedAt.elapsedSeconds - 3_600)
        let second = try #require(FreightOffer(lane: first.originalLane, time: earlier, premiums: first.premiums))
        try #require(second.id != first.id && second.isOpen(at: game.now))
        game.state.board.offers.append(second)
        let a = try game.sign(first)
        let b = try game.sign(second)
        #expect(game.boarded.consignments.map(\.id) == [a.id, b.id])

        _ = try game.fly(to: vesta)
        try game.land()
        let receipt = try #require(game.state.ledger.latest)
        #expect(Set(receipt.throughDeliveries.map(\.id)) == [a.id, b.id])
        #expect(receipt.throughDeliveries.allSatisfy { $0.payment > 0 })
        #expect(game.vestaWater == 2_000, "Each paid job is one load for its buyer")
        #expect(game.runs(ceres, vesta) == 1_000, "One crossing is one run")
        #expect(try game.reloaded() == game.state)
    }

    /// A direct job and through freight for the same buyer on one
    /// crossing: two loads, one run.
    @Test func aDirectJobAndThroughFreightOnOneCrossingShareTheRun() throws {
        var game = try OrderTestRun.pipit()
        let model = try #require(game.catalog.hulls[mule])
        game.state.player.ownedShips[game.ship] = model.stockShip(id: game.ship, serial: 1)
        game.state.board = .posted(for: game.state, catalog: game.catalog)
        let direct = try game.job(coolant)
        let earlier = GameTime(elapsedSeconds: direct.postedAt.elapsedSeconds - 3_600)
        let posting = try #require(FreightOffer(lane: direct.originalLane, time: earlier, premiums: direct.premiums))
        game.state.board.offers.append(posting)
        let through = try game.sign(posting)

        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false,
                               profiles: [.economy], destinations: [vesta])
        let plan = try #require(desk.jobs.first { $0.offer.id == direct.id }?.best)
        try game.send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        #expect(flight.manifest.contract?.id == direct.id)
        try game.land()
        let receipt = try #require(game.state.ledger.latest)
        #expect(receipt.deliveredContract && receipt.throughDeliveries.map(\.id) == [through.id])
        #expect(game.vestaWater == 2_000)
        #expect(game.runs(ceres, vesta) == 1_000)
        #expect(try game.reloaded() == game.state)
    }

    /// Through freight from two origins landing together: each buyer load
    /// and each posted lane once, and nothing for the leg between them.
    @Test func throughFreightFromTwoOriginsCountsEachPostedLane() throws {
        var game = try OrderTestRun.pipit()
        let first = try game.sign(try game.job(coolant))
        _ = try game.fly(to: mars)
        try game.land()
        // Make room in the Pipit's hold for two more units.
        for (item, units) in game.boarded.freeCargo.sorted(by: { $0.key.rawValue < $1.key.rawValue }) where units > 0 {
            try game.send(.sell(commodity: item, quantity: units, station: mars, ship: game.ship))
        }
        let lane = FreightLane("Arcadia water for Quiet Works", id: FreightLaneID(rawValue: "test.arcadia-vesta-water"),
                               from: mars, to: vesta, cargo: water, quantity: 2, payment: 120, days: 120,
                               earlyDays: 90, earlyBonus: 0, priorityDays: 60, priorityBonus: 0)
        game.catalog.freightLanes.append(lane)
        let posting = try #require(FreightOffer(lane: lane, time: game.now))
        game.state.board.offers.append(posting)
        try game.send(.buy(commodity: water, quantity: 2, station: mars, ship: game.ship))
        let second = try game.state.consign(posting.id, ship: game.ship, catalog: game.catalog)
        #expect(game.state.freightHistory == nil)

        _ = try game.fly(to: vesta)
        try game.land()
        let receipt = try #require(game.state.ledger.latest)
        #expect(Set(receipt.throughDeliveries.map(\.id)) == [first.id, second.id])
        #expect(game.vestaWater == 2_000)
        #expect(game.runs(ceres, vesta) == 1_000 && game.runs(mars, vesta) == 1_000)
        #expect(game.runs(ceres, mars) == 0)
    }

    /// The pure rule: loads repeat per paid job, runs never repeat within
    /// one arrival, and authored or private work adds nothing.
    @Test func oneArrivalRecordsEveryLoadAndEachLaneOnce() throws {
        let game = try OrderTestRun.pipit()
        let job = try game.job(coolant)
        let twin = try #require(FreightOffer(lane: job.originalLane, time: GameTime(elapsedSeconds: job.postedAt.elapsedSeconds - 60)))
        let other = try #require(game.catalog.freightLanes.first {
            $0.destination == vesta && $0.commodity != water && game.catalog.takesMarketRate($0)
        }.flatMap { FreightOffer(lane: $0, time: game.now) })
        let private_ = try #require(FreightOffer(lane: job.originalLane, time: game.now, commission: "commission.test"))
        var state = game.state
        state.recordPublicDeliveries([job, twin, other, private_], catalog: game.catalog)
        let rules = try #require(game.catalog.freightDemand)
        let history = try #require(state.freightHistory)
        #expect(history.buyer(FreightHistory.buyer(vesta, water), at: game.now, rules: rules) == 2_000)
        #expect(history.buyer(FreightHistory.buyer(vesta, other.commodity), at: game.now, rules: rules) == 1_000)
        let lanes = Set([FreightHistory.route(job.origin, vesta), FreightHistory.route(other.origin, vesta)])
        for lane in lanes { #expect(history.route(lane, at: game.now, rules: rules) == 1_000) }
        // Nothing paid, nothing recorded.
        var none = game.state
        none.recordPublicDeliveries([private_], catalog: game.catalog)
        none.recordPublicDeliveries([], catalog: game.catalog)
        #expect(none.freightHistory == nil)
    }

    /// Unpaid closures never move rates: a lapse, a release, or a buyer
    /// that could not take the shipment.
    @Test func lapsedReleasedAndRefusedFreightRecordNothing() throws {
        var lapsed = try OrderTestRun.pipit()
        let late = try lapsed.sign(try lapsed.job(coolant))
        try lapsed.send(.advanceTime(to: late.dueAt.addingDays(2)))
        #expect(lapsed.state.outcome(of: late.id)?.kind == .lapsed)
        #expect(lapsed.state.freightHistory == nil)

        var released = try OrderTestRun.pipit()
        let given = try released.sign(try released.job(coolant))
        try released.send(.releaseFreight(given.id, ship: released.ship))
        #expect(released.state.outcome(of: given.id)?.kind == .released)
        #expect(released.state.freightHistory == nil)

        // A buyer that cannot take the shipment when the ship lands refuses
        // it. Holds keep that room in play, so the full warehouse is set
        // on the arrival itself.
        var refused = try OrderTestRun.pipit()
        let held = try refused.sign(try refused.job(coolant))
        let flight = try refused.fly(to: vesta)
        var state = refused.state
        state.currentTime = flight.arrivesAt
        var market = try #require(state.markets[vesta])
        let capacity = try #require(refused.catalog.stations[vesta]?.marketRules[water]?.storageCapacity)
        market.lastUpdatedAt = flight.arrivesAt
        market.listings[water]?.stockMilli = capacity * 1_000
        state.markets[vesta] = market
        try state.settle(flight, catalog: refused.catalog)
        #expect(state.outcome(of: held.id)?.kind == .refused)
        #expect(state.ledger.latest?.throughDeliveries.isEmpty == true)
        #expect(state.freightHistory == nil)
    }

    /// Signed through freight priced by the market keeps those terms at the
    /// origin, at a layover and in flight, across a rebalance and a release
    /// that withdraws the lane, and pays exactly them on arrival.
    @Test func signedMarketTermsSurviveARebalanceAndAWithdrawnLaneAtEveryStage() throws {
        var game = try OrderTestRun.pipit()
        try game.postWithRecentSupply()
        let job = try game.job(coolant)
        let terms = try #require(job.demand)
        #expect(terms.supplyPercent < 0 && job.lane.payment < job.originalLane.payment)
        let signed = try game.sign(job)

        let first = try #require(game.catalog.freightDemand)
        var next = first
        next.edition += 1
        next.supplyPercent = 4
        next.routePercent = 2
        next.lowestPercent = -12
        var rebalanced = game.catalog
        rebalanced.freightDemand = next
        rebalanced.earlierFreightDemand = [first]
        try rebalanced.validateFreightDemand()
        var withdrawn = rebalanced
        withdrawn.freightLanes.removeAll { $0.id == coolant }

        func check(_ stage: String) throws {
            #expect(try game.reloaded() == game.state, "\(stage)")
            for catalog in [rebalanced, withdrawn] {
                let loaded = try game.reloaded(in: catalog)
                #expect(loaded.consignments == [signed], "\(stage)")
                #expect(loaded.consignments.first?.offer.demand == terms, "\(stage)")
            }
            // A save that forges the terms is refused, wherever the hull is.
            var forged = game.state
            let changed = FreightDemand(edition: 99, percent: terms.percent, supplyMilli: terms.supplyMilli,
                                        supplyPercent: terms.supplyPercent, routeMilli: terms.routeMilli,
                                        routePercent: terms.routePercent, season: terms.season,
                                        seasonPercent: terms.seasonPercent, seasonEnds: terms.seasonEnds)
            let offer = try #require(FreightOffer(lane: job.originalLane, time: job.postedAt, premiums: job.premiums, demand: changed))
            forged.player.ownedShips[game.ship]?.consignments = [
                Consignment(offer: offer, ship: game.ship, signedAt: signed.signedAt, basis: signed.basis)
            ]
            #expect(throws: CommandRejection.self, "\(stage)") { try forged.restored(in: game.catalog) }
            // So is a premium the season never drew, under a real edition.
            var premium = game.state
            let season = FreightDemand(edition: terms.edition, percent: terms.percent + 25, supplyMilli: terms.supplyMilli,
                                       supplyPercent: terms.supplyPercent, routeMilli: terms.routeMilli,
                                       routePercent: terms.routePercent, season: .carrierShortage, seasonPercent: 25,
                                       seasonEnds: job.postedAt.addingDays(90))
            try #require(season.isWellFormed)
            let raised = try #require(FreightOffer(lane: job.originalLane, time: job.postedAt, premiums: job.premiums, demand: season))
            premium.player.ownedShips[game.ship]?.consignments = [
                Consignment(offer: raised, ship: game.ship, signedAt: signed.signedAt, basis: signed.basis)
            ]
            #expect(throws: CommandRejection.self, "\(stage)") { try premium.restored(in: game.catalog) }
            #expect(throws: CommandRejection.self, "\(stage)") { try premium.restored(in: withdrawn) }
        }

        try check("signed at the origin")
        _ = try game.fly(to: mars)
        try check("in flight to the layover")
        try game.land()
        try check("at the layover")
        #expect(game.state.freightHistory?.route(FreightHistory.route(ceres, mars), at: game.now, rules: first) ?? 0 == 0)
        let final = try game.fly(to: vesta)
        try check("in flight to the buyer")

        // What the buyer still remembers when the ship lands.
        let key = FreightHistory.buyer(vesta, water)
        let remembered = game.state.freightHistory?.buyer(key, at: final.arrivesAt, rules: first) ?? 0
        #expect(remembered > 0)
        let payment = try #require(signed.offer.terms(at: final.arrivesAt)?.payout)

        // Land under the withdrawn, rebalanced release: the signed terms
        // pay, and the buyer that took the cargo still counts the load.
        var later = game
        later.catalog = withdrawn
        later.state = try game.reloaded(in: withdrawn)
        try later.land()
        let receipt = try #require(later.state.ledger.latest)
        #expect(receipt.throughDeliveries.map(\.payment) == [payment])
        #expect(receipt.throughDeliveries.first?.offer.demand == terms)
        #expect(later.state.freightHistory?.buyer(key, at: later.now, rules: next) ?? 0 ==
            min(next.supplyLimit * 1_000, remembered + 1_000))
        #expect(later.state.freightHistory?.route(FreightHistory.route(ceres, vesta), at: later.now, rules: next) ?? 0 > 0)

        // Under the release that signed it, the delivery counts once.
        try game.land()
        #expect(game.state.ledger.latest?.throughDeliveries.map(\.payment) == [payment])
        #expect(game.vestaWater == min(first.supplyLimit * 1_000, remembered + 1_000))
        #expect(try game.reloaded() == game.state)
    }

    /// A save from before market rates (the last published format) with a
    /// direct job in flight: no market fields, no through freight. It loads
    /// under today's rules, pays its catalog terms and counts once.
    @Test func aDirectJobInFlightFromAnEarlierFormatLoadsAndCountsOnce() throws {
        var legacy = try OrderTestRun.pipit()
        legacy.catalog.freightDemand = nil
        legacy.catalog.earlierFreightDemand = []
        legacy.state.board = .posted(for: legacy.state, catalog: legacy.catalog)
        let desk = FreightDesk(state: legacy.state, catalog: legacy.catalog, planner: planner, windows: false,
                               profiles: [.economy], destinations: [vesta])
        let plan = try #require(desk.jobs.first { $0.offer.lane.id == coolant && $0.best?.affordable == true }?.best)
        try legacy.send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: legacy.ship))
        let flight = try #require(legacy.state.activeJourney)
        let contract = try #require(flight.manifest.contract)
        #expect(contract.demand == nil)
        let json = String(decoding: try JSONEncoder().encode(legacy.state), as: UTF8.self)
        // Built here, not a published file: the keys this format never had
        // are absent, so the load below reads what an earlier save holds.
        for key in ["\"demand\"", "\"freightHistory\"", "\"consignment\"", "\"savedConsignments\"",
                    "\"savedConsignmentOutcomes\"", "\"savedVoyagePlans\"", "\"savedPlanCounter\""] {
            #expect(!json.contains(key), "An earlier-format save has no \(key)")
        }

        var current = legacy
        current.catalog = GameContent.newCareer.catalog
        let loaded = try current.sleep(0).state
        #expect(loaded.activeJourney?.manifest.contract == contract)
        current.state = loaded
        try current.land()
        let receipt = try #require(current.state.ledger.latest)
        #expect(receipt.deliveryPayment == contract.payout(at: flight.arrivesAt))
        #expect(current.vestaWater == 1_000 && current.runs(ceres, vesta) == 1_000)
        #expect(try current.reloaded() == current.state)
    }

    /// The route explanation says how crossings and stops count.
    @Test func theRouteReasonExplainsCrossingsAndStops() throws {
        var game = try OrderTestRun.pipit()
        game.state.recordPublicDeliveries([try game.job(coolant)], catalog: game.catalog)
        game.state.board = .posted(for: game.state, catalog: game.catalog)
        let job = try game.job(coolant)
        let route = try #require(job.demandReasons(in: game.catalog).first { $0.text.hasPrefix("More haulers") })
        #expect(route.detail.contains("Each crossing counts once"))
        #expect(route.detail.contains("freight via other stops counts on these ports"))
        let supply = try #require(job.demandReasons(in: game.catalog).first { $0.text.contains("still has your") })
        #expect(supply.detail.contains("one per paid job"))
    }
}
