import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let earth = StationID(rawValue: "station.earth-luna-gateway")
private let venus = StationID(rawValue: "station.venus-aerostat-exchange")
private let callisto = StationID(rawValue: "station.callisto-freeport")
private let baseID = ShipHullID(rawValue: "hull.caravel")
private let handler = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())

private struct DatedClock: UnixWallClock {
    let value: Int64
    func nowUnixSeconds() -> Int64 { value }
}

private extension Yard {
    mutating func announce() throws -> ShipProduction {
        catalog = try catalog.installingContent(GameContent.lastCaravel(), at: state.currentTime)
        return try #require(catalog.shipProductions.first)
    }

    func listing(_ id: ShipHullID, at station: StationID = earth) -> [UsedShip] {
        state.usedShips(at: station, catalog: catalog).filter { $0.ship.hull == id }
    }

    mutating func resume(days: Int = 0) throws {
        let original = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
        let saved = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(original))
        let elapsed = Int64(days) * CoreLoopCommandHandler.gameDaySeconds
        let clock = OfflineReconciler(clock: DatedClock(value: elapsed), maxOfflineGameSeconds: elapsed)
        let summary = try clock.reconcile(saved, catalog: GameContent.coreLoop.catalog, commandHandler: handler)
        catalog = summary.catalog
        state = summary.state
    }
}

private func launchData(_ updates: [String: Any], namespace: String = "meridian.caravel",
                        revision: Int = 1) throws -> Data {
    var payload = try #require(JSONSerialization.jsonObject(with: GameContent.lastCaravel()) as? [String: Any])
    let launch = try #require(payload["shipLaunch"] as? [String: Any])
    payload["shipLaunch"] = launch.merging(updates, uniquingKeysWith: { _, new in new })
    payload["revision"] = revision
    payload["namespace"] = namespace
    return try JSONSerialization.data(withJSONObject: payload)
}

struct ShipProductionTests {
    @Test func theNewPriceBookCoversFactoryOrdersTradeInsAndTheUsedYard() throws {
        let game = GameContent.coreLoop
        let catalog = game.catalog
        for (name, previous, price) in [
            ("gantry", 470_000, 1_000_000), ("narwhal", 510_000, 1_250_000),
            ("massif", 1_610_000, 4_000_000), ("leviathan", 1_920_000, 5_250_000)
        ] {
            let model = try #require(catalog.hulls[ShipHullID(rawValue: "hull." + name)])
            let port = try #require(model.dealers.first)
            var state = game.initialState
            state.player.currentStation = port
            state.player.credits = previous
            let factory = try state.purchaseQuote(for: model.id, catalog: catalog)
            let listing = try #require(state.usedShips(at: port, catalog: catalog).first { $0.ship.hull == model.id })
            let resale = try state.purchaseQuote(listing: listing.id, catalog: catalog)
            #expect(factory.price == price && !factory.affordable)
            #expect(!resale.affordable && resale.price < price)
            #expect(model.tradeValue == price * 7 / 10 && model.tradeValue < resale.price)
            #expect(model.earlierLists?.last == previous)
        }
    }

    @Test func aPreviouslyFiledSeriesRetainsItsPriceBookAcrossAnIncrease() throws {
        let catalog = GameContent.coreLoop.catalog
        let old = try launchData(["baseHull": "hull.gantry", "tank": 138, "driveRating": 195, "price": 405_000],
                                 namespace: "caldera.depth")
        #expect(throws: ContentError.self) { try catalog.installingContent(old) }
        var pin = try ContentPin(old)
        pin.announcedAt = .zero
        let resumed = try catalog.resolving(catalog.contentPacks + [pin])
        #expect(resumed.hulls[ShipHullID(rawValue: "hull.series.caldera.depth")]?.price == 405_000)
        let previous = try launchData(["baseHull": "hull.gantry", "tank": 138, "driveRating": 195, "price": 440_000],
                                      namespace: "caldera.depth")
        var previousPin = try ContentPin(previous)
        previousPin.announcedAt = .zero
        previousPin.filedListPrice = 425_000
        let prior = try catalog.resolving(catalog.contentPacks + [previousPin])
        #expect(prior.hulls[ShipHullID(rawValue: "hull.series.caldera.depth")]?.price == 440_000)
        pin.filedListPrice = 391_111
        #expect(throws: ContentError.self) { try catalog.resolving(catalog.contentPacks + [pin]) }
        let priorOffer = try launchData(["baseHull": "hull.gantry", "tank": 138, "driveRating": 195, "price": 495_000],
                                        namespace: "caldera.depth")
        var filed = try ContentPin(priorOffer)
        filed.announcedAt = .zero
        filed.filedListPrice = 470_000
        let restored = try catalog.resolving(catalog.contentPacks + [filed])
        #expect(restored.hulls[ShipHullID(rawValue: "hull.series.caldera.depth")]?.price == 495_000)
        #expect(throws: ContentError.self) { try catalog.installingContent(priorOffer) }
        let fresh = try launchData(["baseHull": "hull.gantry", "tank": 138, "driveRating": 195, "price": 1_050_000],
                                   namespace: "caldera.depth")
        let installed = try catalog.installingContent(fresh)
        #expect(installed.contentPacks.first(where: { $0.id == "caldera.depth" })?.filedListPrice == 1_000_000)
    }

    @Test func newAndRetiredShipsRespectTheLicenseAndFittedReturnsCannotBeFlippedForProfit() throws {
        let start = GameContent.newCareer
        var yard = Yard()
        yard.state = start.initialState
        yard.catalog = start.catalog
        var draft = try #require(yard.catalog.registry?.draft())
        draft.origin = .offWatch
        draft.home = earth
        try yard.send(.signLicense(draft))
        yard.state.player.credits = 2_000_000
        try yard.fly(to: earth)
        let line = try yard.announce()
        try yard.send(.advanceTime(to: line.retirement))
        let lease = try #require(yard.listing(baseID).first { $0.isLeaseReturn })
        let used = try yard.state.purchaseQuote(listing: lease.id, catalog: yard.catalog)
        let new = try yard.state.purchaseQuote(for: line.successor, catalog: yard.catalog)
        for terms in [used, new] {
            #expect(terms.paidTripsRemaining == ShipTier.medium.qualifyingTrips && terms.affordable && !terms.canPurchase)
            yard.reject(.purchase(terms), .dealerUnavailable)
        }
        let base = try #require(yard.catalog.hulls[baseID])
        let resale = base.tradeValue(at: lease.ship.condition, on: line.retirement) + lease.ship.fittedCredit
        let restored = base.tradeValue(at: 100, on: line.retirement) + lease.ship.fittedCredit
        #expect(resale < used.price)
        #expect(restored < used.price + base.serviceCost(at: lease.ship.condition, on: line.retirement))
    }

    @Test func originalDepreciatesAndFactoryOrdersCloseAtTheExactInstant() throws {
        var yard = Yard(at: earth, credits: 350_000)
        let stock = try yard.offer("caravel")
        let sale = try #require(yard.listing(baseID).first)
        let line = try yard.announce()
        let model = try #require(yard.catalog.hulls[line.successor])
        #expect(model.factoryPaint == .glacier)
        #expect(yard.listing(line.successor).isEmpty)
        #expect(throws: CommandRejection.self) {
            try yard.state.purchaseQuote(for: line.successor, catalog: yard.catalog)
        }
        #expect(try yard.offer("caravel") == stock)
        try yard.send(.advanceTime(to: .init(elapsedSeconds: line.launch.elapsedSeconds - 1)))
        let oldAsk = try yard.state.purchaseQuote(listing: sale.id, catalog: yard.catalog)
        #expect(oldAsk.price == sale.price)
        try yard.send(.advanceTime(to: line.launch))
        let lower = try yard.state.purchaseQuote(listing: sale.id, catalog: yard.catalog)
        #expect(lower.price == sale.price - stock.price / 20)
        yard.reject(.purchase(oldAsk), .staleQuote)
        let reach = try yard.state.purchaseQuote(for: line.successor, catalog: yard.catalog)
        #expect(reach.price == 150_000 && reach.ship.fuel == 124)
        #expect(try yard.offer("caravel").price == 142_000)
        #expect(yard.listing(line.successor).isEmpty)
        try yard.send(.advanceTime(to: .init(elapsedSeconds: line.retirement.elapsedSeconds - 1)))
        let retiring = try yard.offer("caravel")
        let returned = try #require(yard.listing(baseID).first)
        #expect(yard.listing(line.successor).isEmpty)
        try yard.send(.advanceTime(to: line.retirement))
        yard.reject(.purchase(retiring), .dealerUnavailable)
        let inventory = yard.listing(baseID)
        #expect(inventory.count == 2 && yard.listing(line.successor).count == 1)
        #expect(inventory.first?.price == returned.price - stock.price * 7 / 100)
        #expect(inventory.last?.ship.system != nil)
        #expect(try yard.state.purchaseQuote(for: line.successor, catalog: yard.catalog).ship.livery == .glacier)
        var other = yard
        other.state.player.currentStation = callisto
        #expect(throws: CommandRejection.self) {
            try other.state.purchaseQuote(for: line.successor, catalog: other.catalog)
        }
    }

    @Test func offlineHandoverKeepsWorkingShipsAndAddsARealPartsDepot() throws {
        var yard = Yard(at: earth, credits: 300_000)
        let line = try yard.announce()
        try yard.send(.purchase(try yard.offer("caravel")))
        try yard.send(.customize(ship: yard.ship.id, name: "Old Reliable", livery: .solar))
        try yard.send(.install(try yard.part(.stacker)))
        let old = yard.ship
        let hull = try #require(yard.catalog.hulls[baseID])
        #expect(!yard.catalog.suppliers(of: .relay, for: hull, on: line.retirement).contains(callisto))
        #expect(yard.listing(baseID, at: callisto).isEmpty)
        var live = yard
        try live.send(.advanceTime(to: line.handover))
        try yard.resume(days: 2880)
        #expect(yard.state.currentTime == line.handover)
        #expect(yard.listing(baseID, at: callisto) == live.listing(baseID, at: callisto))
        #expect(yard.catalog == live.catalog)
        #expect(yard.ship == old)
        #expect(yard.listing(baseID, at: callisto).count == 2)
        #expect(yard.catalog.suppliers(of: .relay, for: hull, on: line.handover).contains(callisto))
        try yard.fly(to: venus)
        let service = try yard.state.serviceQuote(for: old.id, catalog: yard.catalog)
        #expect(service.provider == line.serviceName)
        #expect(service.cost > hull.serviceCost(at: yard.ship.condition))
        try yard.send(.service(service))
        #expect(yard.ship.record.entries[0].note.contains(line.serviceName))
        #expect(yard.ship.record.captain.voyages == old.record.captain.voyages + 1)
        try yard.resume()
        #expect(yard.ship.registration == old.registration && yard.ship.system == .stacker)
        var depot = Yard(at: callisto, credits: 300_000, hull: baseID)
        let notice = try depot.announce()
        #expect(throws: CommandRejection.self) { try depot.part(.relay) }
        try depot.send(.advanceTime(to: notice.handover))
        try depot.send(.install(try depot.part(.relay)))
        #expect(depot.ship.system == .relay)
    }

    @Test func sellingFittedRetainsBothMountsAndTheHullHistoryWithoutCloningParts() throws {
        var yard = Yard(at: earth, credits: 900_000)
        let original = try #require(yard.listing(baseID).first)
        try yard.send(.purchase(try yard.state.purchaseQuote(listing: original.id, catalog: yard.catalog)))
        let line = try yard.announce()
        yard.state.ledger.completedJobs = 2
        let installed = ShipPlanFit(system: .relay, utility: .auxiliaryTank)
        try yard.send(.install(try yard.state.outfitQuote(installed, for: original.id, catalog: yard.catalog)))
        try yard.send(.customize(ship: original.id, name: "Morning Watch", livery: .solar))
        try yard.send(.refuel(units: yard.ship.fuelCapacity - yard.ship.fuel, station: earth, ship: original.id))
        let old = yard.ship
        let before = CaptainAccounts(state: yard.state, catalog: yard.catalog)
        try yard.send(.advanceTime(to: line.launch))
        let stale = try yard.state.purchaseQuote(for: line.successor, trading: old.id, includingEquipment: true, catalog: yard.catalog)
        try yard.send(.advanceTime(to: line.retirement))
        yard.reject(.purchase(stale), .staleQuote)
        let bare = try yard.state.purchaseQuote(for: line.successor, trading: old.id, catalog: yard.catalog)
        let fitted = try yard.state.purchaseQuote(for: line.successor, trading: old.id, includingEquipment: true, catalog: yard.catalog)
        let current = CaptainAccounts(state: yard.state, catalog: yard.catalog)
        let price = try #require(yard.catalog.hulls[baseID]?.price)
        #expect(before.assets - current.assets == price * 12 / 100)
        #expect(current.holdings.first { $0.id == old.id }?.tradeValue == bare.allowance)
        #expect(fitted.allowance - bare.allowance == old.fittedCredit && fitted.equipmentCredit > 0)
        var storage = yard
        try storage.send(.purchase(bare))
        #expect(storage.state.player.storedSystem(.relay, at: earth) == 1)
        #expect(storage.state.player.stored(.auxiliaryTank, at: earth) == 1)
        #expect(storage.listing(baseID).first?.ship.system == nil)
        #expect(storage.listing(baseID).first?.ship.fitting == nil)
        try storage.resume()
        try yard.send(.purchase(fitted))
        #expect(yard.state.player.credits == fitted.balance && yard.ship.hull == line.successor)
        #expect(yard.state.ledger.cash.tradeIns == fitted.allowance)
        #expect(yard.state.player.storedSystem(.relay, at: earth) == 0)
        #expect(yard.state.player.stored(.auxiliaryTank, at: earth) == 0)
        try yard.resume()
        let buyBack = try yard.state.purchaseQuote(listing: old.id, catalog: yard.catalog)
        #expect(buyBack.price > fitted.allowance)
        try yard.send(.purchase(buyBack))
        #expect(yard.listing(baseID).allSatisfy { $0.id != old.id })
        let returned = yard.ship
        #expect(returned.registration == old.registration && returned.displayName == old.displayName)
        #expect(returned.livery == old.livery && returned.condition == old.condition && returned.fuel == old.fuel)
        #expect(returned.record.lifetime == old.record.lifetime && ShipPlanFit(returned) == installed)
        let sales = returned.record.transfers
        #expect(sales.map(\.kind) == [.repurchased, .traded, .purchased])
        #expect(sales.map(\.price) == [buyBack.price, fitted.allowance, original.price])
        #expect(sales.map(\.equipment) == [installed, installed, .stock])
        try yard.resume()
        #expect(yard.ship == returned)
        let expired = try yard.state.serviceQuote(for: returned.id, catalog: yard.catalog)
        try yard.send(.advanceTime(to: line.handover))
        yard.reject(.service(expired), .staleQuote)
        let fresh = try yard.state.serviceQuote(for: old.id, catalog: yard.catalog)
        #expect(fresh.cost == (expired.cost * 115 + 99) / 100 && fresh.provider == line.serviceName)
    }

    @Test func revisionsCannotChangeAFiledLaunchAndUnsupportedEditsAreRejected() throws {
        var yard = Yard(at: earth, credits: 200_000)
        let initial = yard.catalog
        for bad: [String: Any] in [
            ["baseHull": "hull.cicada"], ["baseHull": "hull.no-such-ship"], ["asset": "../other.png"],
            ["servicePort": "station.no-such-port"], ["hold": 99], ["series": "  "], ["price": 142_000],
            ["price": 163_301], ["tank": 128], ["tank": 115], ["driveRating": 168], ["driveRating": 185],
            ["launchInDays": 0], ["overlapDays": 89], ["serviceDays": Int.max], ["paint": "unknown"],
            ["announcedAt": 12], ["burns": ["express"]], ["passengerSeats": 9]
        ] {
            let data = try launchData(bad)
            #expect(throws: ContentError.self) { try initial.installingContent(data) }
        }
        let data = try GameContent.lastCaravel()
        #expect(throws: ContentError.self) { try initial.installingContent(data, at: .init(elapsedSeconds: .max)) }
        let line = try yard.announce()
        let original = yard.catalog.hulls[line.original]
        let model = yard.catalog.hulls[line.successor]
        for bad in [try launchData(["driveRating": 179], revision: 2),
                    try launchData(["baseHull": line.successor.rawValue], namespace: "later.launch"),
                    try launchData([:], namespace: "different.successor")] {
            #expect(throws: ContentError.self) { try yard.catalog.installingContent(bad) }
        }
        try yard.send(.advanceTime(to: line.retirement))
        try yard.send(.purchase(try yard.state.purchaseQuote(for: line.successor, catalog: yard.catalog)))
        let owned = yard.ship
        yard.catalog = try yard.catalog.installingContent(launchData([:], revision: 2), at: yard.state.currentTime)
        yard.catalog = try yard.catalog.settingContent(line.id, enabled: false)
        try yard.resume()
        #expect(yard.catalog.shipProductions == [line])
        #expect(yard.catalog.hulls[line.original] == original && yard.catalog.hulls[line.successor] == model)
        #expect(yard.ship == owned)
        #expect(throws: CommandRejection.self) { try yard.offer("caravel") }
    }

    @Test func everyEligibleModelKeepsItsArtworkAndWorkQualifications() throws {
        let scene = GameContent.coreLoop
        let catalogue = scene.catalog
        let bases = catalogue.hullsByPrice.filter(\.supportsVariant)
        #expect(bases.count == catalogue.hullsByPrice.filter { $0.tier != .starter }.count)
        for old in bases {
            let data = try launchData(["baseHull": old.id.rawValue, "price": old.price + old.price / 20,
                                       "tank": old.tank + old.tank / 20, "driveRating": old.driveRating + old.driveRating / 20,
                                       "series": "II"], namespace: "trial." + old.id.rawValue)
            let candidate = try catalogue.installingContent(data, at: scene.initialState.currentTime)
            let line = try #require(candidate.shipProductions.first)
            let next = try #require(candidate.hulls[line.successor])
            #expect(next.asset == old.asset && next.design == old.design && next.systems == old.systems)
            #expect(next.capabilities == old.capabilities && next.passengerSeats == old.passengerSeats)
            #expect(next.tier == old.tier && next.hold == old.hold && next.bay == old.bay && next.burns == old.burns)
            #expect(next.dealers == old.dealers && next.localServiceOnly == old.localServiceOnly)
            for lane in catalogue.freightLanes {
                #expect(lane.accepts(next) == lane.accepts(old))
            }
            let report = try #require(scene.initialState.simulateContent(data, catalog: catalogue).first?.shipLaunch)
            #expect(report.rangeChecks.count == 3 * old.dealers.count * (catalogue.stations.count - 1))
            #expect(report.rangeChecks.allSatisfy { !$0.originalReachable || $0.successorReachable })
            #expect(!report.crossings.isEmpty, "No matched flights for \(old.displayName)")
            #expect(!report.profitable.isEmpty, "No profitable return for \(old.displayName)")
        }
    }

    @Test func draftComparesTheSameLoadsAndKeepsTheOriginalCareerUntouched() throws {
        var yard = Yard(at: earth)
        let state = yard.state
        let data = try GameContent.lastCaravel()
        let reports = try state.simulateContent(data, catalog: yard.catalog)
        let test = try #require(reports.first?.shipLaunch)
        let replay = try state.simulateContent(data, catalog: yard.catalog)
        #expect(replay.first?.shipLaunch == test)
        let price = try #require(yard.catalog.hulls[baseID]?.price)
        #expect(test.originalUsedBefore - test.originalUsedAfter == price * 12 / 100)
        #expect(!test.profitable.isEmpty && test.premium == 8000)
        #expect(test.crossings.allSatisfy { $0.successor.net >= $0.original.net && $0.successor.fuel <= $0.original.fuel })
        #expect(test.crossings.contains { ($0.withDrive?.fuel ?? .max) < $0.successor.fuel })
        #expect(test.crossings.contains { ($0.originalWithDrive?.fuel ?? .max) < $0.original.fuel })
        #expect(test.crossings.allSatisfy { !$0.cargo.isEmpty })
        #expect(test.rangeChecks.contains { !$0.originalReachable && $0.successorReachable })
        #expect((test.premiumRecoveryTrips ?? 0) > GameState.firstPurchaseTrips)
        print("Trial: recovery \(test.premiumRecoveryTrips ?? 0), in range \(test.rangeChecks.filter(\.originalReachable).count) → \(test.rangeChecks.filter(\.successorReachable).count) / \(test.rangeChecks.count)")
        #expect(state == yard.state && yard.catalog.shipProductions.isEmpty)
        print("Trial: \(test.profitable.count)/\(test.crossings.count) profitable returns, mean saving \(test.meanSaving ?? -1), used \(test.originalUsedBefore) → \(test.originalUsedAfter)")
        _ = try yard.announce()
        #expect(yard.state == state)
    }
}
