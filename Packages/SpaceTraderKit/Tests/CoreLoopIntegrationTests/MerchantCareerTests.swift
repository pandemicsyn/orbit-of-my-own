import Foundation
import GameContent
import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let scenario = GameContent.newCareer
private let book = scenario.catalog
private let rules = book.registry!
private let calc = DeterministicTransferCalculator()
private let handler = CoreLoopCommandHandler(transferQuoting: calc)
private let planner = GameTransferPlanner(transferQuoting: calc)
private let marsPort = StationID(rawValue: "station.mars-arcadia-exchange")
private let machine = CommodityID(rawValue: "commodity.machinery")

private struct LicenseClock: UnixWallClock {
    var elapsed: Int64
    func nowUnixSeconds() -> Int64 { elapsed }
}

private struct LicensedRun {
    var state = scenario.initialState

    init(_ origin: CaptainOrigin = .ownName, seed: UInt64 = 31) throws {
        state.worldSeed = seed
        var draft = rules.draft()
        draft.origin = origin
        if origin == .offWatch { draft.home = rules.earth }
        try send(.signLicense(draft))
    }

    var ship: ShipID { state.player.activeShip! }

    mutating func send(_ command: GameCommand) throws {
        let transition = handler.transition(for: command, from: state, catalog: book)
        if case .rejected(let failure) = transition.result { throw failure }
        state = transition.state
        try state.checkCaptain(catalog: book)
    }

    mutating func reload(seconds: Int64 = 0) throws {
        let save = SaveEnvelope(savedAtUnixSeconds: 0, state: state)
        let bytes = try JSONEncoder().encode(save)
        let checkpoint = try JSONDecoder().decode(SaveEnvelope.self, from: bytes)
        #expect(save == checkpoint)
        state = try OfflineReconciler(clock: LicenseClock(elapsed: seconds)).reconcile(
            checkpoint, catalog: book, commandHandler: handler
        ).state
    }

    mutating func open() throws {
        try send(.sell(commodity: machine, quantity: 1, station: rules.ceres, ship: ship))
        try deliver(name: state.player.boardedShip?.hull == .pipit ? "Relief engineer" : "Arcadia coolant")
    }

    mutating func waitForJob(_ name: String, refreshes: Int = 25) throws {
        for _ in 0..<refreshes {
            let offers = FreightDesk(state: state, catalog: book, planner: planner, windows: false).jobs
            if offers.contains(where: { $0.offer.lane.name == name && $0.best?.affordable == true }) { return }
            let next = state.currentTime.elapsedSeconds + 90 * CoreLoopCommandHandler.gameDaySeconds
            try send(.advanceTime(to: .init(elapsedSeconds: next)))
        }
        Issue.record("No reachable \(name) in \(refreshes) postings")
    }

    /// Earn the ship through real passenger work so the license, ledger,
    /// standing, cash and the unfinished private commissions agree. Only
    /// one lane runs each way, so both buyers and the route sit at the
    /// market-rate floor: 158 to 179 legs, against 42 to 73 at catalog
    /// rates. The limit fails a further slowdown of this worst case.
    mutating func shuttle(to port: StationID, cash: Int) throws {
        for _ in 0..<200 {
            if state.shipyardTripsRemaining == 0 && state.player.credits >= cash && state.player.currentStation == port { return }
            let job = state.player.currentStation == rules.earth ? "First rehearsal" : "Tug handover"
            try waitForJob(job)
            try deliver(name: job, burns: BurnProfile.allCases)
        }
        Issue.record("Could not fund the exchange at \(port)")
    }

    mutating func depart(name: String, burns: [BurnProfile] = [.economy]) throws -> ActiveJourney {
        let desk = FreightDesk(state: state, catalog: book, planner: planner, windows: false, profiles: burns)
        let job = try #require(desk.jobs.first { $0.offer.lane.name == name },
                               "Missing \(name). Available jobs: \(desk.jobs.map { $0.offer.lane.name })")
        let plan = try #require(job.best)
        #expect(plan.affordable)
        #expect(plan.waitSeconds == 0)
        let port = try #require(state.player.currentStation)
        for purchase in plan.purchases {
            try send(.buy(commodity: purchase.commodity, quantity: purchase.quantity, station: port, ship: ship))
        }
        if plan.forecast.fuelToBuy > 0 {
            try send(.refuel(units: plan.forecast.fuelToBuy, station: port, ship: ship))
        }
        try send(.signAndDepart(offer: job.id, burnProfile: plan.forecast.quote.burnProfile, ship: ship))
        let flight = try #require(state.activeJourney)
        #expect(flight.manifest.contract == job.offer)
        #expect(flight.manifest.forecastNet == plan.forecast.net)
        return flight
    }

    mutating func deliver(name: String, burns: [BurnProfile] = [.economy]) throws {
        let flight = try depart(name: name, burns: burns)
        try send(.advanceTime(to: flight.arrivesAt))
        #expect(state.ledger.latest?.deliveryPayment == flight.manifest.contract?.payout(at: flight.arrivesAt))
        #expect(state.ledger.latest?.realizedNet == flight.manifest.forecastNet)
    }
}

struct MerchantCareerTests {
    @Test func savingForAModelNeverDebitsCashAndTradesStayInTheCollection() throws {
        var run = try LicensedRun()
        let mule = ShipHullID(rawValue: "hull.mule")
        let initial = run.state.player
        #expect(run.state.collectedModels(in: book) == [.pipit])
        try run.send(.saveFor(mule))
        #expect(run.state.player == initial)
        try run.reload()
        #expect(run.state.savingsTarget == mule)
        #expect(throws: CommandRejection.self) { try run.send(.saveFor(.pipit)) }
        #expect(throws: CommandRejection.self) { try run.send(.saveFor(.init(rawValue: "hull.invalid"))) }
        try run.open()
        try run.shuttle(to: rules.earth, cash: 30_000)
        let tank = try #require(book.hulls[.init(rawValue: "hull.sounding")])
        let rating = run.state.rating(for: tank, in: book)
        #expect(rating.specialty == .tank && rating.trainingRemaining == 0)
        #expect(run.state.qualifyingRuns(.tank, in: book) >= 3)
        #expect(rating.tripsRemaining == max(0, 40 - run.state.ledger.paidTrips))
        let saved = try #require(run.state.savings(in: book))
        #expect(saved.funded && saved.rating.qualified)
        let trade = try run.state.purchaseQuote(for: mule, trading: run.ship, catalog: book)
        try run.send(.purchase(trade))
        #expect(run.state.savingsTarget == nil)
        #expect(run.state.player.ownedShips.count == 1)
        for _ in 0..<4 {
            let exchange = try run.state.purchaseQuote(for: .pipit, trading: run.ship, catalog: book)
            try run.send(.purchase(exchange))
        }
        #expect(!run.state.usedShips(at: rules.earth, catalog: book).contains { $0.isTradeIn && $0.ship.hull == mule })
        try run.reload()
        #expect(run.state.collectedModels(in: book).isSuperset(of: [.pipit, mule]))
        #expect(run.state.savingsTarget == nil)
    }

    @Test func unsignedDraftHasNoSideEffectsAndCannotDepart() throws {
        let initial = scenario.initialState
        let draft = rules.draft()
        let invalid: [CaptainLicense] = [
            ("  ", "ROOK"), ("Valid", "!!!"), ("Name\nHidden", "N123"), ("Valid", "TOO-LONG-RADIO"),
        ].map { CaptainLicense(name: $0.0, callsign: $0.1, portrait: .m2, home: rules.ceres, origin: .ownName) }
        for command in invalid.map(GameCommand.signLicense) + [.advanceTime(to: initial.currentTime), .readCaptainLog, .sendPostcard] {
            let transition = handler.transition(for: command, from: initial, catalog: book)
            #expect(!transition.result.wasAccepted)
            #expect(transition.state == initial)
        }
        var offWatch = draft
        offWatch.origin = .offWatch
        #expect(!handler.transition(for: .signLicense(offWatch), from: initial, catalog: book).result.wasAccepted)
        for _ in 1...100 { _ = try rules.randomLicense().validated(in: rules) }
        #expect(initial.player.credits == 1_600)
    }

    @Test(arguments: CaptainOrigin.allCases)
    func eachOriginSupportsEveryPortraitAndPaysOnce(_ origin: CaptainOrigin) throws {
        for portrait in CaptainPortrait.allCases {
            let draft = CaptainLicense(name: "   José O’Neil  ", callsign: " sun-7 ", portrait: portrait,
                                       home: rules.earth, origin: origin)
            let valid = handler.transition(for: .signLicense(draft), from: scenario.initialState, catalog: book)
            let record = try #require(valid.state.captain)
            #expect(record.license.name == "José O’Neil")
            #expect(record.license.callsign == "SUN-7")
            #expect(record.license.portrait == portrait)
            #expect(valid.state.player.credits == 1_600 + origin.workingCapital)
            #expect(valid.state.player.currentStation == rules.ceres)
            #expect(record.hasMail && record.log.map(\.id) == [.licensed])
            let again = handler.transition(for: .signLicense(rules.draft()), from: valid.state, catalog: book)
            #expect(!again.result.wasAccepted)
            #expect(again.state == valid.state)
        }
    }

    @Test func watchesPostcardSurvivesTheStarlinerAndRelaunch() throws {
        var run = try LicensedRun(.offWatch)
        try run.send(.readCaptainLog)
        #expect(run.state.captain?.hasMail == false)
        #expect(!handler.transition(for: .sendPostcard, from: run.state, catalog: book).result.wasAccepted)
        let seat = try #require(planner.starlinerOptions(for: run.state, catalog: book)[rules.venus]?.cheapest)
        try run.send(.book(seat))
        try run.reload()
        try run.send(.advanceTime(to: seat.arrival))
        let record = try #require(run.state.captain)
        #expect(record.hasMail && record.received(.gardens))
        #expect(record.visits[rules.venus] == seat.arrival)
        #expect(record.deliveries.isEmpty)
        try run.send(.sendPostcard)
        try run.reload()
        #expect(run.state.captain?.received(.postcard) == true)
        #expect(!handler.transition(for: .sendPostcard, from: run.state, catalog: book).result.wasAccepted)
    }

    @Test func repairOpensThreeMutuallyExclusiveSharesWithOneCreditPerArrival() throws {
        var run = try LicensedRun()
        try run.open()
        #expect(run.state.captain?.received(.firstInvoice) == true)
        let leg = try run.depart(name: "Belt Three spares", burns: BurnProfile.allCases)
        try run.send(.advanceTime(to: .init(elapsedSeconds: leg.arrivesAt.elapsedSeconds - 86_400)))
        var live = run
        try live.send(.advanceTime(to: leg.arrivesAt))
        try run.reload(seconds: 1)
        #expect(run.state == live.state)
        #expect(run.state.captain?.received(.repaired) == true)
        #expect(run.state.captain?.available(.vale, in: rules) == true)
        let shares = run.state.board.offers.filter { $0.commission == .vale }
        #expect(shares.map(\.quantity) == [6, 10, 20])
        let jobs = FreightDesk(state: run.state, catalog: book, planner: planner).jobs
        #expect(jobs.filter { $0.offer.commission == .vale }.map(\.offer.quantity) == [6])
        try run.deliver(name: "Vale’s packet run", burns: BurnProfile.allCases)
        #expect(run.state.captain?.completed(.vale) == 1)
        #expect(run.state.captain?.jobs(at: marsPort) == 2)
        #expect(run.state.captain?.available(.family, in: rules) == true)
        let prior = run.state
        try run.reload()
        #expect(run.state == prior)
        try run.deliver(name: "Family overflow", burns: BurnProfile.allCases)
        #expect(run.state.captain?.available(.family, in: rules) == false)
        #expect(run.state.captain?.received(.helpedFamily) == true)
        #expect(!run.state.board.offers.contains { $0.commission == .family })
    }

    @Test func lunarTugRunLeadsToTwoPersonalContractsAndRegularRates() throws {
        var run = try LicensedRun(.offWatch)
        try run.open()
        try run.deliver(name: "Lunar tug reserve")
        #expect(run.state.captain?.available(.finch, in: rules) == true)
        try run.reload()
        try run.deliver(name: "Finch’s express", burns: BurnProfile.allCases)
        #expect(run.state.captain?.available(.rook, in: rules) == true)
        #expect(run.state.captain?.available(.finch, in: rules) == false)
        #expect(run.state.captain?.available(.family, in: rules) == false)
        try run.deliver(name: "Rook’s priority spares", burns: BurnProfile.allCases)
        let repeatWork = try #require(run.state.board.offers.first { $0.lane.name == "Arcadia coolant" })
        #expect(repeatWork.rateBonus == 55)
        #expect(repeatWork.lane.payment == 1_155)
        try run.reload()
        try run.waitForJob("Arcadia coolant")
        try run.deliver(name: "Arcadia coolant", burns: BurnProfile.allCases)
        #expect(run.state.captain?.jobs(at: marsPort) == 3)
    }
}

extension MerchantCareerTests {
    @Test func actualBackgroundRatesReachTheLedgerAndTheDealer() throws {
        var miner = try LicensedRun(.beltRat)
        let work = try #require(miner.state.board.offers.first { $0.lane.name == "Arcadia coolant" })
        #expect(work.rateBonus == 110)
        try miner.open()
        #expect(miner.state.ledger.latest?.deliveryPayment == 1_210)
        #expect(miner.state.ledger.cash.deliveries == 1_210)

        var dealer = try LicensedRun(.corporate)
        try dealer.open()
        try dealer.deliver(name: "Lunar tug reserve")
        let terms = try dealer.state.purchaseQuote(for: .init(rawValue: "hull.mule"), trading: dealer.ship, catalog: book)
        let retail = try #require(book.hulls[terms.ship.hull]).price
        #expect(terms.price == retail - retail / 20)
        #expect(terms.paidTripsRemaining == 23 && !terms.canPurchase)
        #expect(throws: CommandRejection.self) { try dealer.send(.purchase(terms)) }
        try dealer.reload()

        var crew = try LicensedRun(.dockworker)
        try crew.open()
        try crew.deliver(name: "Lunar tug reserve")
        let cost = try crew.state.refitCost(.freightRack, ship: crew.ship, catalog: book)
        #expect(cost == 1_920)
        try crew.send(.refit(.freightRack, ship: crew.ship))
        #expect(crew.state.ledger.cash.fittings == cost)
        try crew.reload()

        var courier = try LicensedRun(.courier)
        try courier.open()
        try courier.deliver(name: "Tug handover")
        let mail = try #require(courier.state.board.offers.first { $0.lane.name == "Arcadia dispatches" })
        let base = try #require(book.freightLanes.first { $0.id == mail.lane.id }).payment
        #expect(mail.rateBonus == base * 15 / 100)
        #expect(mail.lane.payment == base + mail.rateBonus + mail.demandAdjustment)
    }

    @Test func privatePostingExpiresButTheIntroductionSurvives() throws {
        var run = try LicensedRun()
        try run.open()
        try run.deliver(name: "Tug handover")
        let old = try #require(run.state.board.offers.first { $0.commission == .finch })
        try run.send(.advanceTime(to: GameTime(elapsedSeconds: old.acceptUntil.elapsedSeconds + 1)))
        let declined = handler.transition(for: .signAndDepart(offer: old.id, burnProfile: .standard, ship: run.ship),
                                          from: run.state, catalog: book)
        #expect(!declined.result.wasAccepted)
        #expect(declined.state == run.state)
        #expect(run.state.captain?.available(.finch, in: rules) == true)
        #expect(run.state.board.offers.contains { $0.commission == .finch && $0.id != old.id })
        try run.reload()
    }

    @Test func regularWorkCanEarnValeWithoutTheCrisis() throws {
        var run = try LicensedRun(.dockworker)
        try run.open()
        for index in 1...2 {
            try run.waitForJob("Mine overhaul")
            try run.deliver(name: "Mine overhaul", burns: BurnProfile.allCases)
            if index == 1 {
                #expect(run.state.captain?.available(.vale, in: rules) == false)
                try run.waitForJob("Arcadia coolant")
                try run.deliver(name: "Arcadia coolant", burns: BurnProfile.allCases)
            }
        }
        #expect(run.state.captain?.available(.vale, in: rules) == true)
        #expect(run.state.captain?.received(.repaired) == false)
        #expect(run.state.captain?.available(.family, in: rules) == false)
    }
}

extension MerchantCareerTests {
    @Test func eachOfValesThreeLoadsCanOnlyBeSettledOnce() throws {
        var run = try LicensedRun(.beltRat)
        try run.open()
        try run.deliver(name: "Belt Three spares", burns: BurnProfile.allCases)
        for allocation in 1...3 {
            try run.waitForJob("Vale’s water share")
            let flight = try run.depart(name: "Vale’s water share", burns: BurnProfile.allCases)
            #expect(flight.manifest.contract?.rateBonus == 0)
            try run.reload()
            try run.send(.advanceTime(to: flight.arrivesAt))
            #expect(run.state.captain?.completed(.vale) == allocation)
            let paid = run.state
            try run.reload()
            #expect(run.state == paid)
            #expect(run.state.captain?.available(.vale, in: rules) == (allocation < 3))
            try run.waitForJob("Mine overhaul")
            try run.deliver(name: "Mine overhaul", burns: BurnProfile.allCases)
        }
        #expect(run.state.captain?.log.filter { $0.id == .lastAllotment }.count == 1)
        #expect(!run.state.board.offers.contains { $0.commission == .vale })
        try run.waitForJob("Arcadia coolant")
        let preferred = try #require(run.state.board.offers.first { $0.lane.name == "Arcadia coolant" })
        #expect(preferred.premiums == [.minersRate, .regular])
        #expect(preferred.rateBonus == 165) // 10% out of Ceres plus 5% as a Mars regular.
        try run.deliver(name: "Arcadia coolant", burns: BurnProfile.allCases)
    }

    @Test func earthLunaCanIntroduceFinchWithoutTheTugContract() throws {
        var run = try LicensedRun(.dockworker)
        try run.send(.sell(commodity: machine, quantity: 1, station: rules.ceres, ship: run.ship))
        try run.waitForJob("Gateway cisterns")
        try run.deliver(name: "Gateway cisterns", burns: BurnProfile.allCases)
        #expect(run.state.captain?.available(.finch, in: rules) == false)
        try run.waitForJob("Belt pantry")
        try run.deliver(name: "Belt pantry", burns: BurnProfile.allCases)
        try run.waitForJob("Gateway cisterns")
        try run.deliver(name: "Gateway cisterns", burns: BurnProfile.allCases)
        try run.reload()
        #expect(run.state.captain?.jobs(at: rules.earth) == 2)
        #expect(run.state.captain?.available(.finch, in: rules) == true)
        #expect(run.state.captain?.available(.family, in: rules) == false)
        try run.waitForJob("Finch’s express")
        try run.deliver(name: "Finch’s express", burns: BurnProfile.allCases)
        #expect(run.state.captain?.available(.rook, in: rules) == true)
    }
}

extension MerchantCareerTests {
    @Test func overnightFreightStopsAtTheSameArrivalAndPaysOnce() throws {
        var run = try LicensedRun(.dockworker)
        try run.send(.sell(commodity: machine, quantity: 1, station: rules.ceres, ship: run.ship))
        let flight = try run.depart(name: "Arcadia coolant")
        let day = CoreLoopCommandHandler.gameDaySeconds
        let halfway = (flight.arrivesAt.elapsedSeconds - run.state.currentTime.elapsedSeconds) / (2 * day)
        #expect(halfway > 0 && halfway < 100)
        var live = run
        try live.send(.advanceTime(to: flight.arrivesAt))

        var early = run
        try early.reload(seconds: halfway)
        #expect(early.state.activeJourney == flight)
        #expect(early.state.currentTime.elapsedSeconds == run.state.currentTime.elapsedSeconds + halfway * day)
        try early.reload(seconds: 32_000)
        #expect(early.state == live.state)

        let away = try OfflineReconciler(clock: LicenseClock(elapsed: 32_000)).reconcile(
            .init(savedAtUnixSeconds: 0, state: run.state), catalog: book, commandHandler: handler
        )
        #expect(!away.wasCapped)
        #expect(away.advancedGameSeconds == flight.arrivesAt.elapsedSeconds - run.state.currentTime.elapsedSeconds)
        #expect(away.state == live.state)
        #expect(away.events.count == 1)
        #expect(away.envelope.savedAtUnixSeconds == 32_000)
        let again = try OfflineReconciler(clock: LicenseClock(elapsed: 32_000)).reconcile(
            away.envelope, catalog: book, commandHandler: handler
        )
        #expect(again.state == live.state)
        #expect(again.events.isEmpty)
        #expect(again.state.captain?.jobs(at: marsPort) == 1)
        let afterDocking = try OfflineReconciler(clock: LicenseClock(elapsed: 64_000)).reconcile(
            again.envelope, catalog: book, commandHandler: handler
        )
        #expect(!afterDocking.wasCapped)
        #expect(afterDocking.advancedGameSeconds == 32_000)
        #expect(afterDocking.state.ledger.completedJobs == 1)
    }

    @Test func overnightStarlinerMakesEveryBookedConnectionAndLeavesTheShipBehind() throws {
        var run = try LicensedRun(.offWatch)
        let packet = run.ship
        let ticket = try #require(planner.starlinerOptions(for: run.state, catalog: book)[rules.venus]?.cheapest)
        #expect(ticket.legs.count > 1)
        try run.send(.book(ticket))
        let docked = run.state.player.ownedShips[packet]
        var live = run
        for leg in ticket.legs {
            try live.send(.advanceTime(to: leg.departure))
            try live.send(.advanceTime(to: leg.arrival))
        }
        try run.reload(seconds: 28_800)
        #expect(run.state == live.state)
        #expect(run.state.currentTime == ticket.arrival)
        #expect(run.state.captain?.received(.gardens) == true)
        #expect(run.state.captain?.visits.count == 2)
        #expect(run.state.player.ownedShips[packet] == docked)
        #expect(run.state.player.currentStation == rules.venus)
        #expect(run.state.player.activeShip == nil)
        #expect(run.state.ledger.cash.fares == ticket.charge)
        try run.reload()
        #expect(run.state == live.state)
    }
}

extension MerchantCareerTests {
    @Test func paidTripsOpenNewAndUsedPurchasesOnTheTwentyFifthArrival() throws {
        var run = try LicensedRun()
        // Selling the starting spare at its loading port is not a trip.
        try run.send(.sell(commodity: machine, quantity: 1, station: rules.ceres, ship: run.ship))
        #expect(run.state.shipyardTripsRemaining == 25)
        try run.deliver(name: "Relief engineer")
        for _ in 1..<24 {
            let job = run.state.player.currentStation == marsPort ? "Tug handover" : "First rehearsal"
            try run.waitForJob(job)
            try run.deliver(name: job, burns: BurnProfile.allCases)
        }
        try run.reload()
        #expect(run.state.ledger.paidTrips == 24 && run.state.shipyardTripsRemaining == 1)
        let listed = try #require(run.state.usedShips(at: rules.earth, catalog: book).first { $0.ship.hull == .pipit })
        let fresh = try run.state.purchaseQuote(for: .pipit, catalog: book)
        let used = try run.state.purchaseQuote(listing: listed.id, trading: run.ship, catalog: book)
        for quote in [fresh, used] {
            #expect(quote.affordable && !quote.canPurchase && quote.paidTripsRemaining == 1)
            let denied = handler.transition(for: .purchase(quote), from: run.state, catalog: book)
            guard case .rejected(let error) = denied.result else {
                Issue.record("The dealer accepted a purchase one trip too early")
                return
            }
            #expect(error.reason == .dealerUnavailable)
            #expect(denied.state == run.state && denied.events.isEmpty)
        }

        try run.waitForJob("First rehearsal")
        let flight = try run.depart(name: "First rehearsal", burns: BurnProfile.allCases)
        #expect(run.state.shipyardTripsRemaining == 1)
        try run.reload(seconds: flight.arrivesAt.elapsedSeconds - run.state.currentTime.elapsedSeconds)
        #expect(run.state.ledger.paidTrips == 25 && run.state.shipyardTripsRemaining == 0)
        let brandNew = try run.state.purchaseQuote(for: .cicada, trading: run.ship, catalog: book)
        let sale = try #require(run.state.usedShips(at: marsPort, catalog: book).first { $0.ship.hull == .cicada })
        let secondhand = try run.state.purchaseQuote(listing: sale.id, catalog: book)
        for quote in [brandNew, secondhand] {
            #expect(quote.canPurchase && quote.paidTripsRemaining == 0)
            var buyer = run
            try buyer.send(.purchase(quote))
            try buyer.reload()
            #expect(buyer.state.player.activeShip == quote.ship.id)
            #expect(buyer.state.ledger.paidTrips == 25 && buyer.state.shipyardTripsRemaining == 0)
            #expect(buyer.state.player.credits == quote.balance)
        }
    }

    @Test func waterAllocationFollowsItsCaptainIntoALargerHold() throws {
        var run = try LicensedRun()
        try run.open()
        try run.deliver(name: "Belt Three spares", burns: BurnProfile.allCases)
        try run.deliver(name: "Vale’s packet run", burns: BurnProfile.allCases)
        let price = try #require(book.hulls[.init(rawValue: "hull.mule")]).price
        try run.shuttle(to: marsPort, cash: price + 3_000)
        let exchange = try run.state.purchaseQuote(for: .init(rawValue: "hull.mule"), trading: run.ship, catalog: book)
        try run.send(.purchase(exchange))
        try run.waitForJob("Mine overhaul")
        try run.deliver(name: "Mine overhaul", burns: BurnProfile.allCases)
        try run.waitForJob("Vale’s full allocation")
        let offered = FreightDesk(state: run.state, catalog: book, planner: planner).jobs
        #expect(offered.filter { $0.offer.commission == .vale }.map(\.offer.quantity).sorted() == [6, 10, 20])
        try run.deliver(name: "Vale’s full allocation", burns: BurnProfile.allCases)
        try run.reload()
        #expect(run.state.captain?.completed(.vale) == 2)
        #expect(run.state.ledger.latest?.manifest.contract?.quantity == 20)
    }

    @Test func parkPacketForFinchAndReturnByLinerAfterEarningAMule() throws {
        var run = try LicensedRun()
        let packet = run.ship
        try run.open()
        try run.deliver(name: "Belt Three spares", burns: BurnProfile.allCases)
        try run.deliver(name: "Vale’s packet run", burns: BurnProfile.allCases)
        try run.waitForJob("Tug handover")
        try run.deliver(name: "Tug handover", burns: BurnProfile.allCases)
        let price = try #require(book.hulls[.init(rawValue: "hull.mule")]).price
        try run.shuttle(to: rules.earth, cash: price + 3_000)
        let terms = try run.state.purchaseQuote(for: .init(rawValue: "hull.mule"), catalog: book)
        #expect(terms.balance >= 0)
        try run.send(.purchase(terms))
        let mule = run.ship
        #expect(mule != packet)
        #expect(run.state.player.ownedShips[packet]?.berth == rules.earth)
        try run.waitForJob("Greenhouse rations")
        try run.deliver(name: "Greenhouse rations", burns: BurnProfile.allCases)
        let trip = try #require(planner.starlinerOptions(for: run.state, catalog: book)[rules.earth]?.cheapest)
        let cash = run.state.player.credits
        let packetBefore = run.state.player.ownedShips[packet]
        let preview = planner.workAtBerth(for: packet, after: trip, state: run.state, catalog: book)
        #expect(preview?.affordable == true)
        #expect(run.state.player.credits == cash)
        let paid = run.state.ledger.completedJobs
        try run.send(.book(trip))
        try run.reload(seconds: 32_000)
        #expect(run.state.player.credits == cash - trip.charge)
        #expect(run.state.player.ownedShips[mule]?.berth == marsPort)
        #expect(run.state.player.ownedShips[packet] == packetBefore)
        #expect(run.state.ledger.completedJobs == paid)
        try run.send(.board(ship: packet))
        try run.waitForJob("Finch’s express")
        try run.deliver(name: "Finch’s express", burns: BurnProfile.allCases)
        #expect(run.state.captain?.available(.rook, in: rules) == true)
        #expect(run.state.captain?.available(.finch, in: rules) == false)
    }
}

extension MerchantCareerTests {
    @Test func brokenLicenseAndAlteredRatesAreRejectedBeforeOfflineProgress() throws {
        let run = try LicensedRun(.beltRat)
        let clock = OfflineReconciler(clock: LicenseClock(elapsed: 0))
        let file = try JSONEncoder().encode(SaveEnvelope(savedAtUnixSeconds: 0, state: run.state))
        let json = try #require(String(data: file, encoding: .utf8))
        for (original, replacement) in [
            (#""callsign":"KESTREL""#, #""callsign":"-""#),
            (#""id":"licensed""#, #""id":"vale""#),
            (#""rateBonus":110"#, #""rateBonus":999"#),
            (#""readCount":0"#, #""readCount":77"#),
            (#""openingBalance":1600"#, #""openingBalance":2000"#)
        ] {
            let changed = json.replacingOccurrences(of: original, with: replacement)
            #expect(changed != json)
            let checkpoint = try JSONDecoder().decode(SaveEnvelope.self, from: Data(changed.utf8))
            #expect(throws: OfflineReconciliationError.self) {
                try clock.reconcile(checkpoint, catalog: book, commandHandler: handler)
            }
        }
    }

    @Test func explicitTimeLimitStillConstrainsAnAuthorizedTrip() throws {
        var run = try LicensedRun(.offWatch)
        let ticket = try #require(planner.starlinerOptions(for: run.state, catalog: book)[rules.venus]?.earliest)
        try run.send(.book(ticket))
        let capped = try OfflineReconciler(clock: LicenseClock(elapsed: 8_000), maxOfflineGameSeconds: 10).reconcile(
            .init(savedAtUnixSeconds: 0, state: run.state), catalog: book, commandHandler: handler
        )
        #expect(capped.wasCapped)
        #expect(capped.advancedGameSeconds == 10)
        #expect(capped.state.player.currentStation == nil)
        #expect(capped.state.passage?.ticket == ticket)
        #expect(capped.state.ledger.cash.fares == ticket.charge)
    }
}
