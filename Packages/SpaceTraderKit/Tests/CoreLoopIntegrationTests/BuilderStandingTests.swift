import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let earth = StationID(rawValue: "station.earth-luna-gateway")
private let venus = StationID(rawValue: "station.venus-aerostat-exchange")
private let mercury = StationID(rawValue: "station.mercury-helios-forge")
private let callisto = StationID(rawValue: "station.callisto-freeport")
private let water = CommodityID(rawValue: "commodity.water")
private let mail = CommodityID(rawValue: "commodity.mail")
private let mule = ShipHullID(rawValue: "hull.mule")
private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

private extension MerchantRegistry {
    /// The same registry with the builder ladders swapped out.
    func replacingBuilders(_ builders: [BuilderRelationship] = [], milestones extra: [StoryMilestone] = [],
                           commissions jobs: [CommissionDefinition] = []) -> MerchantRegistry {
        let moments = Set(self.builders.flatMap { $0.rungs.map(\.moment) } + self.builders.compactMap { $0.edition?.invitation })
        let owned = Set(self.builders.flatMap { $0.rungs.map(\.commission) } + self.builders.compactMap { $0.edition?.commission })
        return MerchantRegistry(
            homes: homes, earth: earth, ceres: ceres, venus: venus, mail: mail, postcardPrompt: postcardPrompt,
            milestones: milestones.filter { !moments.contains($0.id) } + extra,
            commissions: commissions.filter { !owned.contains($0.id) } + jobs, builders: builders)
    }

    /// A quick Kite ladder flown between Mars and Ceres: one load per rung.
    func quickKite(trusted: Bool = true) -> MerchantRegistry {
        let intro: CaptainMoment = "test.kite.intro"
        let first: CaptainCommission = "test.kite.first", second: CaptainCommission = "test.kite.second"
        let account: CaptainCommission = "test.kite.account"
        func lane(_ id: FreightLaneID, _ from: StationID, _ to: StationID) -> FreightLane {
            FreightLane("Kite test \(id.rawValue)", id: id, from: from, to: to, cargo: water, quantity: 2, payment: 900,
                        days: 700, earlyDays: 410, earlyBonus: 60, priorityDays: 240, priorityBonus: 120)
        }
        let parts = BuilderPrivilege.partsRate.moment, rate = BuilderPrivilege.mailRate.moment
        let top: [BuilderRung] = trusted ? [.init("Trusted", moment: rate, commission: account, privilege: .mailRate)] : []
        return replacingBuilders(
            [BuilderRelationship(.kite, contact: .init(key: "kite", name: "Nia Sato", role: "Dispatch chief", office: mars),
                                 introduction: "Deliver once to Mars.", rungs: [
                                     .init("Introduced", moment: intro, commission: first),
                                     .init("Known", moment: parts, commission: second, yards: [mars], privilege: .partsRate),
                                 ] + top)],
            milestones: [
                .init(intro, when: .deliveries(1, at: mars), authorityAt: mars, message: .init("Nia Sato", "Hello", "Hi {callsign}.")),
                .init(parts, when: .completed(first), authorityAt: mars, message: .init("Nia Sato", "Known", "Parts.")),
            ] + (trusted ? [.init(rate, when: .completed(second), authorityAt: mars, message: .init("Nia Sato", "Trusted", "Mail."))] : []),
            commissions: [
                .init(first, sender: "Nia Sato", unlockedBy: intro, lanes: [lane("test.kite.first", mars, ceres)]),
                .init(second, sender: "Nia Sato", unlockedBy: parts, lanes: [lane("test.kite.second", ceres, mars)]),
            ] + (trusted ? [.init(account, sender: "Nia Sato", unlockedBy: rate, limit: 5,
                                  lanes: [lane("test.kite.account", mars, ceres)])] : []))
    }
}

private extension OrderTestRun {
    mutating func fly(_ commission: CaptainCommission) throws {
        let desk = FreightDesk(state: state, catalog: catalog, planner: planner, windows: false, profiles: [.economy])
        let load = try #require(desk.jobs.first { $0.offer.commission == commission }?.best)
        try send(.schedule(.route([ScheduledLeg(plan: load)]), ship: ship))
        _ = try? send(.setPaused(false))
        state = try sleep().state
        #expect(state.activeJourney == nil)
    }

    mutating func flyFirstDispatch() throws {
        try send(.schedule(.route([first()]), ship: ship))
        state = try sleep().state
    }

    /// Unit fixture only: credit the work directly, without a voyage.
    mutating func credit(_ lane: FreightLane, commission: CaptainCommission? = nil, times: Int = 1) throws {
        let registry = try #require(catalog.registry)
        let offer = try #require(FreightOffer(lane: lane, time: now, commission: commission))
        let time = now
        for _ in 0..<times { try state.captain?.delivered(offer, at: time, repaired: false, registry: registry) }
    }

    /// Unit fixture only: introduce and promote every builder to `rung`.
    mutating func promoteAll(to rung: Int) throws {
        let registry = try #require(catalog.registry)
        let time = now
        for port in [mars, earth, venus, mercury] { state.captain?.visit(port, at: time, registry: registry) }
        let work = try #require(catalog.freightLanes.first { $0.destination == mars && $0.commodity == water })
        try credit(work, times: 3)
        for relation in registry.builders {
            for step in relation.rungs.prefix(rung) {
                let job = try #require(registry.commission(step.commission))
                try credit(job.lanes[0], commission: job.id, times: job.limit)
            }
        }
    }
}

struct BuilderStandingTests {
    @Test func fourBuildersHaveNamedContactsReachableWorkAndModestPay() throws {
        let catalog = GameContent.newCareer.catalog
        try catalog.validateFreight()
        let registry = try #require(catalog.registry)
        #expect(registry.builders.map(\.contact.key) == BuilderContact.portraitKeys)
        #expect(registry.builders.map(\.builder) == Shipbuilder.factoryBuilders)
        #expect(registry.builders.map(\.contact.name) == ["Nia Sato", "Bram Okeke", "Darya Volkov", "Sol Almeida"])
        #expect(registry.builders.map(\.contact.role) == ["Dispatch chief", "Dealer", "Rigging forewoman", "Thermal engineer"])
        #expect(registry.builders.map { $0.rungs.compactMap(\.privilege) } == [[.mailRate], [.hullRate], [.partsRate], []])
        for relation in registry.builders {
            #expect(relation.rungs.map(\.title) == ["Introduced", "Known", "Trusted"])
            #expect(relation.rungs.map { registry.commission($0.commission)?.limit } == [2, 3, 20])
            for part in relation.builder.systems {
                let usual = catalog.suppliers(of: part)
                #expect(relation.rungs.flatMap(\.yards).allSatisfy { !usual.contains($0) }, "\(relation.id) yards add a counter")
            }
            for (index, step) in relation.rungs.enumerated() {
                let job = try #require(registry.commission(step.commission))
                for lane in job.lanes {
                    let units = lane.quantity * (catalog.commodities[lane.commodity]?.cargoUnitsPerItem ?? .max)
                    // The first two rungs fit a starting Pipit, Cicada or Petrel.
                    #expect(index == 2 || units <= 16, "\(lane.id.rawValue) fits a starter")
                    #expect(units <= 40 && lane.payment + lane.priorityBonus <= 4_400, "\(lane.id.rawValue) is no windfall")
                    #expect(!lane.isSpecialist)
                }
            }
        }

        let game = try OrderTestRun(origin: .ownName)
        let standings = game.state.builderStandings(in: game.catalog)
        #expect(standings.count == 4)
        for standing in standings {
            #expect(standing.rung == nil && standing.commission == nil && standing.yards.isEmpty)
            #expect(standing.title == "Not yet introduced")
            #expect(standing.next?.rung == 0 && standing.next?.requirement == standing.introduction)
            #expect(standing.next?.ports == [standing.contact.office])
        }
    }

    @Test func offWatchMeetsSolAtVenusAndAnOlderSaveRecognizesThatTripOnce() throws {
        var game = try OrderTestRun(origin: .offWatch)
        let original = game.catalog
        let registry = try #require(original.registry)
        var legacy = game
        legacy.catalog.registry = registry.replacingBuilders()
        try legacy.catalog.validateFreight()

        try game.flyFirstDispatch()
        #expect(game.state.player.currentStation == venus)
        let pelagic = try #require(game.state.builderStanding(for: .pelagic, in: game.catalog))
        #expect(pelagic.rung == 0 && pelagic.title == "Introduced")
        #expect(pelagic.commission == .pelagicSamples && pelagic.remaining == 2)
        #expect(pelagic.ports == [ceres, mars])
        #expect(pelagic.next?.rung == 1 && pelagic.next?.remaining == 2 && pelagic.next?.yards == [ceres])
        let captain = try #require(game.state.captain)
        #expect(captain.message(.pelagicIntroduction, catalog: game.catalog).from.hasPrefix("Sol Almeida"))
        #expect(game.state.builderStanding(for: .kite, in: game.catalog)?.rung == nil)
        #expect(try game.sleep(0).state == game.state)

        try legacy.flyFirstDispatch()
        #expect(legacy.state.captain?.received(.pelagicIntroduction) == false)
        let before = legacy.state
        legacy.catalog = original
        legacy.state = try legacy.sleep(0).state
        #expect(legacy.state.captain?.log.last?.id == .pelagicIntroduction)
        #expect(legacy.state.captain?.log.last?.at == before.currentTime)
        #expect(legacy.state.ledger == before.ledger && legacy.state.player == before.player)
        #expect(try legacy.sleep(0).state == legacy.state)
    }

    @Test func flownWorkEarnsAYardThePartsRateAndThenTheMailRate() throws {
        var game = try OrderTestRun(origin: .ownName)
        game.catalog.registry = try #require(game.catalog.registry).quickKite()
        try game.catalog.validateFreight()
        let pipit = try #require(game.catalog.hulls[.pipit])
        let dart = ShipSystem.dart
        #expect(game.state.systemPrice(dart) == dart.spec.price)

        try game.flyFirstDispatch()
        #expect(game.state.player.currentStation == mars)
        #expect(game.state.builderStanding(for: .kite, in: game.catalog)?.commission == "test.kite.first")
        let refused = #expect(throws: CommandRejection.self) { try game.state.systemQuote(dart, for: game.ship, catalog: game.catalog) }
        #expect(refused?.reason == .dealerUnavailable)

        try game.fly("test.kite.first")
        #expect(game.state.player.currentStation == ceres)
        var kite = try #require(game.state.builderStanding(for: .kite, in: game.catalog))
        #expect(kite.rung == 1 && kite.privileges == [.partsRate] && kite.licensed.isEmpty)
        #expect(kite.yards == [BuilderYard(station: mars, rung: 1, parts: [.dart, .longwing, .horizon, .sunfoil, .salon])])
        let shrike = try #require(game.catalog.hulls[.shrike])
        #expect(game.state.systemSuppliers(of: .salon, for: shrike, catalog: game.catalog).contains(mars))
        #expect(game.state.systemSuppliers(of: .salon, for: pipit, catalog: game.catalog).isEmpty)
        #expect(game.state.systemSuppliers(of: .sunfoil, for: shrike, catalog: game.catalog).isEmpty)
        #expect(game.state.systemPrice(dart) == dart.spec.price * 4 / 5)
        #expect(game.state.fittingPrice == UtilityFitting.price * 4 / 5)
        #expect(game.state.privilegedYards(for: dart, catalog: game.catalog) == [mars])
        #expect(game.state.privilegedYards(for: .stacker, catalog: game.catalog).isEmpty)
        #expect(game.state.systemSuppliers(of: dart, for: pipit, catalog: game.catalog).contains(mars))
        #expect(game.state.captain?.holds(.mailRate) == false)

        try game.fly("test.kite.second")
        #expect(game.state.player.currentStation == mars)
        let earned = try #require(game.state.captain?.earned(.mailRate))
        #expect(earned == game.now)
        let post = try #require(game.catalog.freightLanes.first { $0.commodity == mail })
        let rate = FreightPremium.courierRate
        #expect(!game.state.careerPremiums(for: post, postedAt: GameTime(elapsedSeconds: earned.elapsedSeconds - 1), in: game.catalog).contains(rate))
        #expect(game.state.careerPremiums(for: post, in: game.catalog).filter { $0 == rate }.count == 1)
        #expect(game.state.board.offers.filter { $0.commodity == mail && $0.commission == nil }.allSatisfy { $0.premiums.contains(rate) })
        #expect(game.state.purchasePrice(for: try #require(game.catalog.hulls[mule])) == game.catalog.hulls[mule]?.price)

        let quote = try game.state.systemQuote(dart, for: game.ship, catalog: game.catalog)
        #expect(quote.builder.parts == dart.spec.price * 4 / 5)
        kite = try #require(game.state.builderStanding(for: .kite, in: game.catalog))
        #expect(kite.rung == 2 && kite.next == nil && kite.privileges == [.partsRate, .mailRate])
        #expect(kite.commission == "test.kite.account" && kite.remaining == 5 && kite.completedWork == 2)
        #expect(kite.work.map(\.completed) == [1, 1, 0])
        #expect(kite.work[0].lanes.map(\.deliveries) == [1])
        #expect(try game.sleep(0).state == game.state)

        try game.fly("test.kite.account")
        kite = try #require(game.state.builderStanding(for: .kite, in: game.catalog))
        #expect(kite.remaining == 4 && kite.commission == "test.kite.account")
        try game.state.checkCaptain(catalog: game.catalog)
    }

    @Test func legacyLicensesKeepTheirBenefitOnceAndRatesNeverStack() throws {
        let rate = FreightPremium.courierRate
        let ceresMail = FreightLane("Ceres post", id: "test.ceres-post", from: ceres, to: earth, cargo: mail, quantity: 4,
                                    payment: 800, days: 300, earlyDays: 200, earlyBonus: 10, priorityDays: 100, priorityBonus: 20)
        let ceresWater = FreightLane("Ceres water", id: "test.ceres-water", from: ceres, to: earth, cargo: water, quantity: 4,
                                     payment: 800, days: 300, earlyDays: 200, earlyBonus: 10, priorityDays: 100, priorityBonus: 20)
        let stacker = ShipSystem.stacker
        for origin in [CaptainOrigin.courier, .dockworker, .corporate, .beltRat, .ownName] {
            var game = try OrderTestRun(origin: origin)
            let model = try #require(game.catalog.hulls[mule])
            let held = BuilderPrivilege.allCases.filter { $0.origin == origin }
            for privilege in BuilderPrivilege.allCases {
                #expect(game.state.captain?.holds(privilege) == held.contains(privilege), "\(origin) \(privilege) at signing")
            }
            try game.promoteAll(to: 2)
            for standing in game.state.builderStandings(in: game.catalog) {
                #expect(standing.rung == 2 && standing.next == nil && standing.remaining == 20)
                #expect(standing.licensed == standing.privileges.filter(held.contains))
            }
            // Earned or licensed, each benefit applies exactly once.
            #expect(game.state.systemPrice(stacker) == stacker.spec.price * 4 / 5)
            #expect(game.state.fittingPrice == UtilityFitting.price * 4 / 5)
            #expect(game.state.purchasePrice(for: model) == model.price - model.price / 20)
            let post = game.state.careerPremiums(for: ceresMail, in: game.catalog).filter { $0 != .regular }
            #expect(post == [rate], "\(origin) gets one mail rate and never the miners' rate on top")
            let load = game.state.careerPremiums(for: ceresWater, in: game.catalog).filter { $0 != .regular }
            #expect(load == (origin == .beltRat ? [.minersRate] : []))
        }
    }

    @Test func earnedYardsCloseWithTheBuildersOwnNetwork() throws {
        var game = try OrderTestRun(origin: .ownName)
        try game.promoteAll(to: 2)
        game.catalog = try game.catalog.installingContent(GameContent.meridianClosure(), at: game.now)
        let change = try #require(game.catalog.builderTransitions.first { $0.builder == .meridian })
        let model = try #require(game.catalog.hulls[mule])
        let pipit = try #require(game.catalog.hulls[.pipit])
        let vesta = try #require(game.catalog.registry?.relationship(.meridian)?.rungs[1].yards.first)
        #expect(game.state.privilegedYards(for: .relay, catalog: game.catalog) == [vesta, callisto])
        #expect(game.state.systemSuppliers(of: .relay, for: pipit, catalog: game.catalog).isEmpty)

        game.state.currentTime = try #require(change.withdrawal)
        #expect(game.state.privilegedYards(for: .relay, catalog: game.catalog) == [vesta, callisto])
        #expect(!game.state.systemSuppliers(of: .relay, for: model, catalog: game.catalog).contains(mars))

        let closure = try #require(change.closure)
        game.state.currentTime = closure.addingDays(-1)
        game.state.player.currentStation = mars
        game.state.board = .posted(for: game.state, catalog: game.catalog)
        let posted = game.state.board
        let trial = try #require(posted.offers.first { $0.commission == FactoryEdition.loadstar.commission })
        #expect(throws: CommandRejection.self) {
            try game.state.checkReservation(trial, at: closure, catalog: game.catalog)
        }
        try game.state.advanceDock(to: closure, catalog: game.catalog)
        #expect(game.state.board.offers == posted.offers.filter { $0.id != trial.id })
        #expect(game.state.editionYards(.loadstar, catalog: game.catalog).isEmpty)
        #expect(game.state.privilegedYards(for: .relay, catalog: game.catalog).isEmpty)
        #expect(game.state.systemSuppliers(of: .relay, for: model, catalog: game.catalog) ==
            game.catalog.suppliers(of: .relay, for: model, on: closure))
        let meridian = try #require(game.state.builderStanding(for: .meridian, in: game.catalog))
        #expect(meridian.yards.count == 2 && meridian.yards.allSatisfy(\.suspended))
        #expect(game.state.builderStanding(for: .kite, in: game.catalog)?.yards.allSatisfy { !$0.suspended } == true)
    }

    @Test func privateBuilderWorkPostsBesidePublicFreightWithoutDisplacingIt() throws {
        var game = try OrderTestRun(origin: .ownName)
        try game.promoteAll(to: 0)
        #expect(game.state.player.currentStation == ceres)
        let board = FreightBoard.posted(for: game.state, catalog: game.catalog)
        var plain = game.catalog
        plain.registry = try #require(plain.registry).replacingBuilders()
        let without = FreightBoard.posted(for: game.state, catalog: plain)
        let builderWork = Set(game.catalog.registry?.builders.flatMap { $0.rungs.map(\.commission) } ?? [])
        let privateWork = board.offers.compactMap(\.commission).filter(builderWork.contains)
        #expect(Set(privateWork) == [.meridianLotStores, .pelagicSamples])
        #expect(board.offers.filter { $0.commission.map { !builderWork.contains($0) } ?? true } == without.offers)
        #expect(board.offers.filter { $0.commission != nil }.allSatisfy { $0.premiums.isEmpty })
    }

    /// A later release can recognize past work on load, in the same second
    /// the saved board was posted and a mail job was signed from it.
    @Test func aRateRecognizedOnLoadKeepsSignedMailTermsAndRefusesForgedRates() throws {
        let post = FreightLane("Arcadia letters", id: "test.arcadia-letters", from: mars, to: ceres, cargo: mail, quantity: 2,
                               reserve: 120, payment: 640, days: 700, earlyDays: 410, earlyBonus: 40, priorityDays: 240, priorityBonus: 80)
        var game = try OrderTestRun(origin: .ownName)
        game.catalog.freightLanes.append(post)
        var later = game.catalog
        later.registry = try #require(later.registry).quickKite()
        game.catalog.registry = try #require(game.catalog.registry).quickKite(trusted: false)
        try game.catalog.validateFreight()
        try later.validateFreight()
        try game.flyFirstDispatch()
        try game.fly("test.kite.first")
        try game.fly("test.kite.second")
        #expect(game.state.player.currentStation == mars && game.state.board.postedAt == game.now)

        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false, profiles: [.economy])
        let plan = try #require(desk.jobs.first { $0.offer.lane.id == post.id }?.best)
        let offer = try #require(plan.offer)
        #expect(!offer.premiums.contains(.courierRate))
        for item in plan.purchases {
            try game.send(.buy(commodity: item.commodity, quantity: item.quantity, station: mars, ship: game.ship))
        }
        if plan.forecast.fuelToBuy > 0 { try game.send(.refuel(units: plan.forecast.fuelToBuy, station: mars, ship: game.ship)) }
        try game.send(.signAndDepart(offer: offer.id, burnProfile: .economy, ship: game.ship))
        let signed = try #require(game.state.activeJourney?.manifest.contract)
        #expect(signed.postedAt == game.now)
        let board = game.state.board

        game.catalog = later
        game.state = try game.sleep(0).state
        #expect(game.state.captain?.earned(.mailRate) == signed.postedAt)
        #expect(game.state.activeJourney?.manifest.contract == signed)
        #expect(game.state.board == board)
        #expect(try game.sleep(0).state == game.state)
        // The rate counts from here on. Neither an earlier posting nor a
        // posting with invented premiums can claim it.
        #expect(game.state.careerPremiums(for: post, in: game.catalog).contains(.courierRate))
        let earlier = GameTime(elapsedSeconds: signed.postedAt.elapsedSeconds - 1)
        let forged = try #require(FreightOffer(lane: post, time: earlier, premiums: [.courierRate]))
        #expect(!game.state.hasCareerPremiums(forged, catalog: game.catalog))
        let invented = try #require(FreightOffer(lane: post, time: signed.postedAt, premiums: [.courierRate, .minersRate]))
        #expect(!game.state.hasCareerPremiums(invented, catalog: game.catalog))
        let genuine = try #require(FreightOffer(lane: post, time: signed.postedAt, premiums: [.courierRate]))
        #expect(game.state.hasCareerPremiums(genuine, catalog: game.catalog))
    }

    @Test func standingAccountsServeBuyersNoPublicLanePosts() throws {
        let game = try OrderTestRun(origin: .ownName)
        let catalog = game.catalog
        let registry = try #require(catalog.registry)
        let ladders = Set(registry.builders.flatMap { $0.rungs.map(\.commission) })
        var public_: [(StationID, CommodityID)] = (catalog.freightLanes + catalog.settlementLanes +
            game.state.industryRelief(catalog: catalog) +
            registry.commissions.filter { !ladders.contains($0.id) }.flatMap(\.lanes)).map { ($0.destination, $0.commodity) }
        public_ += catalog.stories.flatMap(\.orders).map { ($0.destination, $0.commodity) }
        public_ += catalog.supplyPrograms.flatMap(\.calls).map { ($0.destination, $0.commodity) }
        for relation in registry.builders {
            let account = try #require(registry.commission(relation.rungs[2].commission))
            for lane in account.lanes {
                #expect(!public_.contains { $0 == (lane.destination, lane.commodity) }, "\(lane.id.rawValue) shares a buyer")
            }
        }
    }

    @Test func trustedSaveReceivesEachInvitationOnceWithoutRepricingTheBoard() throws {
        var game = try OrderTestRun(origin: .ownName)
        let registry = try #require(game.catalog.registry)
        let editions = registry.builders.compactMap(\.edition)
        let earlier = registry.builders.map {
            BuilderRelationship($0.builder, contact: $0.contact, introduction: $0.introduction, rungs: $0.rungs)
        }
        let moments = earlier.flatMap { $0.rungs.map(\.moment) }
        let work = earlier.flatMap { $0.rungs.map(\.commission) }
        game.catalog.registry = registry.replacingBuilders(earlier,
            milestones: registry.milestones.filter { moments.contains($0.id) },
            commissions: registry.commissions.filter { work.contains($0.id) })
        try game.promoteAll(to: 2)
        game.state.ledger.completedJobs = try #require(game.state.captain?.lifetimeJobs)
        game.state.board = .posted(for: game.state, catalog: game.catalog)
        let before = game.state
        game.catalog.registry = registry
        game.state = try game.sleep(0).state
        for edition in editions {
            #expect(before.captain?.received(edition.invitation) == false)
            #expect(game.state.captain?.received(edition.invitation) == true)
        }
        #expect(game.state.board == before.board && game.state.player == before.player)
        #expect(try game.sleep(0).state == game.state)
    }

    @Test func evaluationOffersArePrivateAndReachableAtTrusted() throws {
        for level in [1, 2] {
            var game = try OrderTestRun(origin: .ownName)
            try game.promoteAll(to: level)
            let registry = try #require(game.catalog.registry)
            for relation in registry.builders {
                let edition = try #require(relation.edition)
                let job = try #require(registry.commission(edition.commission))
                let lane = try #require(job.lanes.first)
                game.state.player.currentStation = lane.origin
                game.state.player.credits = 20_000
                game.state.board = .posted(for: game.state, catalog: game.catalog)
                let offers = game.state.board.offers.filter { $0.commission == job.id }
                #expect(offers.count == (level == 2 ? 1 : 0))
                if level == 2 {
                    let offer = try #require(offers.first)
                    #expect(offer.premiums.isEmpty && offer.lane.payment > 0)
                    #expect(!LoadScope.ordinary(offer, catalog: game.catalog))
                    let planned = [ShipHullID.pipit, .cicada, .petrel].contains { hull in
                        var probe = game.state
                        probe.player.ownedShips[game.ship] = game.catalog.hulls[hull]?.stockShip(id: game.ship, serial: 1)
                        let desk = FreightDesk(state: probe, catalog: game.catalog, planner: planner,
                                               windows: false, profiles: [.economy])
                        return desk.jobs.first { $0.offer.id == offer.id }?.best != nil
                    }
                    #expect(planned, "\(edition)")
                    #expect(game.state.builderStanding(for: relation.builder, in: game.catalog)?.remaining == 20)
                }
            }
        }
    }

    @Test func evaluationAndNumberedConversionSurviveTradeAndBuyback() throws {
        var game = try OrderTestRun(origin: .ownName)
        try game.flyFirstDispatch()
        // Supply past work and its cash as in the standing fixtures above.
        try game.promoteAll(to: 2)
        try game.credit(try #require(game.catalog.freightLanes.first { $0.destination == mars && $0.commodity == water }))
        game.state.ledger.completedJobs = try #require(game.state.captain?.lifetimeJobs)
        game.state.ledger.cash.deliveries += 100_000
        game.state.player.credits += 100_000
        game.state.board = .posted(for: game.state, catalog: game.catalog)
        try game.send(.purchase(try game.state.purchaseQuote(for: mule, catalog: game.catalog)))
        let id = game.ship
        let edition = FactoryEdition.loadstar
        game.reject(.convertEdition(edition, ship: id))
        try game.fly(edition.commission)
        #expect((game.state.ledger.latest?.deliveryPayment ?? 0) >= 2_180)
        #expect(game.state.captain?.completed(edition.commission) == 1)
        #expect(game.state.builderStanding(for: .meridian, in: game.catalog)?.remaining == 20)
        #expect(game.state.issuedPlate(edition) == nil)
        var away = game
        away.state.player.currentStation = mercury
        away.reject(.convertEdition(edition, ship: id))
        var wrongMake = game
        try wrongMake.send(.purchase(try wrongMake.state.purchaseQuote(for: .pipit, catalog: game.catalog)))
        wrongMake.reject(.convertEdition(edition, ship: wrongMake.ship))
        try wrongMake.send(.convertEdition(edition, ship: id)) // A local parked Mule is eligible.
        #expect(wrongMake.state.player.boardedShip?.record.edition == nil)
        let stale = try game.state.systemQuote(.relay, for: id, catalog: game.catalog)
        #expect(stale.rigging == 1_600)
        try game.send(.convertEdition(edition, ship: id))
        game.reject(.install(stale))
        let fresh = try game.state.systemQuote(.relay, for: id, catalog: game.catalog)
        #expect(fresh.rigging == 0 && fresh.cost == stale.cost - 1_600)
        #expect(fresh.ship.record.edition == edition)
        var forged = game
        forged.state.captain?.plates = nil
        #expect(throws: OfflineReconciliationError.self) { try forged.sleep(0) }
        try game.send(.install(fresh))
        try game.send(.install(try game.state.systemQuote(nil, for: id, catalog: game.catalog)))
        try game.send(.customize(ship: id, name: "Freight Star", livery: .solar))
        try game.send(.purchase(try game.state.purchaseQuote(for: .cicada, trading: id, catalog: game.catalog)))
        game.state = try game.sleep(0).state
        game.reject(.convertEdition(edition, ship: game.ship))
        #expect(game.state.player.boardedShip?.record.edition == nil)
        var cleared = game
        cleared.state.shipExchange?.tradeIns = [:]
        cleared.state = try cleared.sleep(0).state
        cleared.reject(.convertEdition(edition, ship: cleared.ship))
        let listing = try game.state.purchaseQuote(listing: id, catalog: game.catalog)
        #expect(listing.ship.record.edition == edition)
        try game.send(.purchase(listing))
        game.state = try game.sleep(0).state
        let restored = try #require(game.state.player.boardedShip)
        #expect(restored.id == id && restored.livery == .solar && restored.record.edition == edition)
        #expect(game.state.issuedPlate(edition)?.registration == restored.registration)
        #expect(try game.state.systemQuote(.relay, for: id, catalog: game.catalog).cost == 0)
        let registry = try #require(game.catalog.registry)
        #expect(game.state.captain?.available(edition.commission, in: registry) == false)
    }

    @Test func everyBuilderLaneHasAPlanFromItsOrigin() throws {
        let registry = try #require(GameContent.newCareer.catalog.registry)
        var unplanned = Set(registry.builders.flatMap { relation in
            relation.rungs.flatMap { registry.commission($0.commission)?.lanes.map(\.id) ?? [] }
        })
        for origin in [CaptainOrigin.ownName, .offWatch, .dockworker] {
            for rung in 0...2 {
                var game = try OrderTestRun(origin: origin)
                try game.promoteAll(to: rung)
                for relation in registry.builders {
                    let job = try #require(registry.commission(relation.rungs[rung].commission))
                    for lane in job.lanes where unplanned.contains(lane.id) {
                        var probe = game
                        probe.state.player.currentStation = lane.origin
                        probe.state.player.credits = 20_000
                        probe.state.board = .posted(for: probe.state, catalog: probe.catalog)
                        let desk = FreightDesk(state: probe.state, catalog: probe.catalog, planner: planner,
                                               windows: false, profiles: [.economy])
                        if desk.jobs.first(where: { $0.offer.lane.id == lane.id })?.best != nil { unplanned.remove(lane.id) }
                    }
                }
            }
        }
        // Only each account's larger lot waits for a small freighter.
        #expect(unplanned.isSubset(of: ["meridian.account.spares", "caldera.account.rigging", "pelagic.account.train"]), "\(unplanned)")
    }
}
