import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import Testing

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let gantry = ShipHullID(rawValue: "hull.gantry")

private extension OrderTestRun {
    /// Market sales keep the license balance and the cash flow in step.
    mutating func windfall(_ amount: Int) {
        state.ledger.cash.spotSales += amount
        state.player.credits += amount
    }

    mutating func qualify(for tier: ShipTier) throws {
        while state.ledger.paidTrips < tier.qualifyingTrips { try state.ledger.recordOtherPaidTrip() }
    }

    mutating func pass(days: Int) throws {
        try send(.advanceTime(to: now.addingDays(days)))
    }

    var register: CareerRegister { state.careerRegister(in: catalog) }

    /// A hull in the hangar with its title record, as a purchase leaves it.
    mutating func own(_ model: String, serial: Int) {
        let hull = catalog.hulls[ShipHullID(rawValue: "hull." + model)]!
        var ship = hull.stockShip(id: .init(rawValue: "ship.player.\(serial)"), serial: serial)
        ship.record.transfer(.commissioned, at: now, station: ceres, price: hull.price, equipment: ShipPlanFit(ship))
        state.player.ownedShips[ship.id] = ship
    }

    /// As a beta 25 save: Meridian's three founding models, no entries.
    mutating func earlierMeridianCareer() {
        for model in ["mule", "caravel"] { state.recordPurchase(.init(rawValue: "hull." + model), catalog: catalog) }
        state.captain?.models?.wrappedValue.honors = nil
        state.captain?.models?.wrappedValue.carried = nil
    }

    /// Install a Meridian successor and a new builder, then pass their launch.
    mutating func launchNewModels() throws {
        var library = try catalog.installingContent(GameContent.northlight(), at: now)
        library = try library.installingContent(GameContent.lastCaravel(), at: now)
        catalog = library
        let launches = library.hullsByPrice.compactMap { $0.introduction?.launch ?? $0.production?.launch }
        state.currentTime = try #require(launches.max()).addingDays(1)
    }
    var honors: [String: GameTime]? { state.captain?.models?.wrappedValue.honors }
}

struct CareerRegisterTests {
    @Test(arguments: CaptainOrigin.allCases)
    func aNewLicenseStartsWithOpenGoalsAndSavesNoHonors(_ origin: CaptainOrigin) throws {
        let game = try OrderTestRun(sellSpare: false, origin: origin)
        let register = game.register
        let start = try #require(game.catalog.hulls[game.state.player.boardedShip!.hull])
        #expect(register.earned.isEmpty)
        #expect(register.registered == [start.id])
        let trade = try #require(register.distinction(.firstTradeUp))
        #expect(!trade.isEarned && trade.goal == 1)
        #expect(!trade.advancing.isEmpty)
        #expect(trade.advancing.allSatisfy { game.catalog.hulls[$0]!.tier != start.tier })
        // The starting builder's line already shows one model.
        if let line = register.distinction(.builderLine(start.builder)) {
            #expect(line.count == 1 && !line.advancing.contains(start.id))
        }
        let service = game.catalog.hulls.values.filter { $0.availability(at: game.now) != .announced }
        #expect(register.distinction(.baseRegister)?.goal == service.filter(\.isFoundingModel).count)
        #expect(register.inService.count == service.count)
        // Nothing is entered at signing, so a new save encodes as before.
        #expect(game.honors == nil)
        let text = String(decoding: try JSONEncoder().encode(game.state), as: UTF8.self)
        #expect(!text.contains("honors"))
        let next = register.upcoming(limit: 3) { game.state.purchasePrice(for: game.catalog.hulls[$0]!) }
        #expect(!next.isEmpty && next.count <= 3)
        #expect(next.allSatisfy { $0.distinction.advancing.contains($0.model) && !$0.distinction.isEarned })
        let prices = next.map { game.state.purchasePrice(for: game.catalog.hulls[$0.model]!) }
        #expect(prices == prices.sorted())
        let models = register.nextModels(limit: 3) { game.state.purchasePrice(for: game.catalog.hulls[$0]!) }
        #expect(Set(models.map(\.model)).count == models.count && !models.isEmpty)
        #expect(models.allSatisfy { !$0.advances.isEmpty && $0.advances == register.advanced(by: $0.model) })
    }

    @Test func aTradeUpIsEnteredOnceAndSurvivesTheTradeInAndBuyback() throws {
        var game = try OrderTestRun(sellSpare: false, origin: .ownName)
        let model = try #require(game.catalog.hulls[gantry])
        try game.qualify(for: model.tier)
        game.windfall(model.price * 3)
        try game.send(.purchase(game.state.purchaseQuote(for: gantry, catalog: game.catalog)))
        let entered = game.now
        let trade = try #require(game.register.distinction(.firstTradeUp))
        #expect(trade.isEarned && trade.earnedAt == entered && trade.advancing.isEmpty)
        #expect(game.honors == [CareerDistinctionKey.firstTradeUp.rawValue: entered])
        let registered = game.register.registered
        #expect(registered == [.pipit, gantry])

        // Trade the Gantry for a second Pipit, then buy the same Gantry back.
        try game.pass(days: 2)
        try game.send(.purchase(game.state.purchaseQuote(for: .pipit, trading: game.ship, catalog: game.catalog)))
        #expect(!game.state.player.ownedShips.values.contains { $0.hull == gantry })
        #expect(game.register.registered == registered)
        try game.pass(days: 2)
        let lot = try #require(game.state.usedShips(at: ceres, catalog: game.catalog).first { $0.isTradeIn && $0.ship.hull == gantry })
        try game.send(.purchase(game.state.purchaseQuote(listing: lot.id, catalog: game.catalog)))
        #expect(game.register.registered == registered)
        #expect(game.register.distinction(.firstTradeUp)?.earnedAt == entered)
        #expect(game.register.distinction(.everyBand)?.count == 2)

        // Clearing and setting a savings target keeps the entry.
        try game.send(.saveFor(.init(rawValue: "hull.mule")))
        try game.send(.saveFor(nil))
        #expect(game.honors == [CareerDistinctionKey.firstTradeUp.rawValue: entered])
        let restored = try game.sleep(0).state
        #expect(restored.careerRegister(in: game.catalog) == game.register)

        // Lifetime figures come from the lifetime ledger, not the receipts.
        let lifetime = try #require(game.register.lifetime)
        #expect(lifetime.cashSinceLicense == game.state.ledger.cash.change)
        #expect(lifetime.spentOnShips == game.state.ledger.cash.shipsBought && lifetime.spentOnShips > model.price)
        #expect(lifetime.tradeInCredit == game.state.ledger.cash.tradeIns && lifetime.tradeInCredit > 0)
        #expect(lifetime.paidTrips == game.state.ledger.paidTrips)
        #expect(lifetime.portsVisited == game.state.captain?.visits.count)
    }

    @Test func entriesStayEarnedWhenPacksAddModelsAndBuildersLater() throws {
        var game = try OrderTestRun(sellSpare: false, origin: .beltRat)
        for hull in game.catalog.hullsByPrice { game.state.recordPurchase(hull.id, catalog: game.catalog) }
        try game.state.checkCaptain(catalog: game.catalog)
        let complete = game.register
        let founding = try #require(complete.distinction(.baseRegister))
        #expect(founding.isEarned && founding.earnedAt == game.now && founding.goal == game.catalog.hulls.count)
        #expect(complete.distinction(.fullRegister) == nil)
        #expect(complete.open.isEmpty)
        let lines = complete.distinctions.filter { $0.family == .builder }
        #expect(!lines.isEmpty && lines.allSatisfy { $0.goal > 1 && $0.isEarned })
        let yards = try #require(complete.distinction(.everyYard))
        let before = yards.goal

        var library = try game.catalog.installingContent(GameContent.northlight(), at: game.now)
        library = try library.installingContent(GameContent.lastCaravel(), at: game.now)
        game.catalog = library
        let added = library.hullsByPrice.filter { !$0.isFoundingModel }
        #expect(!added.isEmpty)
        let launches = added.compactMap { $0.introduction?.launch ?? $0.production?.launch }
        let launch = try #require(launches.max())
        try game.send(.advanceTime(to: launch.addingDays(1)))
        #expect(added.allSatisfy { $0.availability(at: game.now) != .announced })

        let grown = game.register
        #expect(grown.distinction(.baseRegister)?.earnedAt == founding.earnedAt)
        let all = try #require(grown.distinction(.fullRegister))
        #expect(!all.isEarned && Set(all.advancing) == Set(added.map(\.id)))
        let wider = try #require(grown.distinction(.everyYard))
        #expect(wider.goal == before + 1 && wider.isEarned && wider.outgrown)
        let meridian = try #require(grown.distinction(.builderLine(.meridian)))
        #expect(meridian.isEarned && meridian.outgrown && meridian.remaining == 1)
        #expect(grown.distinctions.filter { $0.family == .builder }.count == lines.count)
        for model in added { #expect(grown.advanced(by: model.id).contains { $0.key == .fullRegister }) }
        try game.state.checkCaptain(catalog: game.catalog)

        for model in added { game.state.recordPurchase(model.id, catalog: game.catalog) }
        let finished = game.register
        #expect(finished.distinction(.fullRegister)?.earnedAt == game.now)
        #expect(finished.distinction(.everyYard)?.earnedAt == yards.earnedAt)
        #expect(finished.open.isEmpty)
        try game.state.checkCaptain(catalog: game.catalog)
    }

    @Test func anEarlierCareerShowsMetEntriesWithoutInventingADate() throws {
        var game = try OrderTestRun(sellSpare: false, origin: .ownName)
        game.state.captain?.models = nil
        game.state.player.ownedShips[.init(rawValue: "ship.player.77")] =
            game.catalog.hulls[gantry]!.stockShip(id: .init(rawValue: "ship.player.77"), serial: 77)
        let trade = try #require(game.register.distinction(.firstTradeUp))
        #expect(trade.isEarned && trade.earnedAt == nil)
    }

    @Test func anEarlierCareerKeepsMetEntriesWhenGoalsGrowAndAfterItsNextPurchase() throws {
        var game = try OrderTestRun(sellSpare: false, origin: .beltRat)
        for hull in game.catalog.hullsByPrice { game.state.recordPurchase(hull.id, catalog: game.catalog) }
        // As a beta 25 save: the same collection, no register entries.
        game.state.captain?.models?.wrappedValue.honors = nil
        game.state.captain?.models?.wrappedValue.carried = nil
        try game.pass(days: 1)
        let before = game.register
        #expect(!before.distinctions.isEmpty && before.distinctions.allSatisfy { $0.isEarned && $0.earnedAt == nil })
        let lines = before.distinctions.filter { $0.family == .builder }.map(\.key)

        var library = try game.catalog.installingContent(GameContent.northlight(), at: game.now)
        library = try library.installingContent(GameContent.lastCaravel(), at: game.now)
        game.catalog = library
        let added = library.hullsByPrice.filter { !$0.isFoundingModel }
        let launches = added.compactMap { $0.introduction?.launch ?? $0.production?.launch }
        try game.send(.advanceTime(to: try #require(launches.max()).addingDays(1)))
        let kept: [CareerDistinctionKey] = [.firstTradeUp, .everyBand, .everyYard, .baseRegister] + lines

        // No purchase yet. The new models raise goals but take nothing away.
        let grown = game.register
        for key in kept {
            let entry = try #require(grown.distinction(key))
            #expect(entry.isEarned && entry.earnedAt == nil, "\(key.rawValue)")
        }
        #expect(grown.distinction(.everyYard)?.outgrown == true)
        #expect(grown.distinction(.fullRegister)?.isEarned == false)

        // The next purchase stores them as carried, still without a date.
        let first = try #require(added.first)
        game.state.recordPurchase(first.id, catalog: game.catalog)
        let book = try #require(game.state.captain?.models?.wrappedValue)
        #expect(Set(book.carried ?? []).isSuperset(of: kept.map(\.rawValue)))
        #expect(book.honors == nil)
        try game.state.checkCaptain(catalog: game.catalog)
        for key in kept { #expect(game.register.distinction(key)?.earnedAt == nil) }
        for model in added.dropFirst() { game.state.recordPurchase(model.id, catalog: game.catalog) }
        #expect(game.honors == [CareerDistinctionKey.fullRegister.rawValue: game.now])
        let restored = try game.sleep(0).state
        #expect(restored.careerRegister(in: game.catalog) == game.register)
        #expect(game.register.open.isEmpty)
    }

    @Test func titleRecordsDateWhenAnEarlierCollectionMetALine() throws {
        var game = try OrderTestRun(sellSpare: false, origin: .beltRat)
        game.earlierMeridianCareer()
        try game.pass(days: 1)
        game.own("mule", serial: 81)
        game.own("caravel", serial: 82)
        try game.launchNewModels()
        let line = try #require(game.register.distinction(.builderLine(.meridian)))
        #expect(line.isEarned && line.earnedAt == nil && line.outgrown)
        // Only the license-date fallback was available before: the starter alone.
        #expect(game.register.distinction(.everyYard)?.isEarned == false)
        game.own("pipit", serial: 83)
        game.state.recordPurchase(.pipit, catalog: game.catalog)
        let book = try #require(game.state.captain?.models?.wrappedValue)
        #expect(book.carried?.contains(CareerDistinctionKey.builderLine(.meridian).rawValue) == true)
        #expect(book.honors?[CareerDistinctionKey.builderLine(.meridian).rawValue] == nil)
        #expect(game.register.distinction(.builderLine(.meridian))?.isEarned == true)
    }

    @Test func anEarlierCheckpointKeepsALineAfterALaterPurchase() throws {
        var game = try OrderTestRun(sellSpare: false, origin: .beltRat)
        game.earlierMeridianCareer()
        try game.pass(days: 1)
        game.own("mule", serial: 81)
        game.own("caravel", serial: 82)
        try game.launchNewModels()
        // A beta 25 purchase after the launch moves the newest acquisition
        // past it. The earlier title records still show the full line.
        game.state.captain?.models?.wrappedValue.collected.insert(.pipit)
        game.own("pipit", serial: 83)
        let line = try #require(game.register.distinction(.builderLine(.meridian)))
        #expect(line.isEarned && line.earnedAt == nil)
        try game.state.checkCaptain(catalog: game.catalog)
    }

    @Test func modelsAcquiredAfterALaunchDoNotEarnTheOldGoal() throws {
        var game = try OrderTestRun(sellSpare: false, origin: .beltRat)
        game.earlierMeridianCareer()
        try game.launchNewModels()
        game.own("mule", serial: 81)
        game.own("caravel", serial: 82)
        let line = try #require(game.register.distinction(.builderLine(.meridian)))
        #expect(!line.isEarned && line.remaining == 1)
    }

    @Test func aLaterNativeFactoryHullKeepsTheFoundingEntryAcrossARestore() throws {
        var game = try OrderTestRun(sellSpare: false, origin: .ownName)
        let founding = game.catalog.hullsByPrice.filter(\.isFoundingModel)
        #expect(Set(founding.map(\.id)) == FoundingEdition.models)
        #expect(founding.allSatisfy { $0.introduction == nil && !$0.isSuccessor })
        for hull in founding { game.state.recordPurchase(hull.id, catalog: game.catalog) }
        let entered = try #require(game.register.distinction(.baseRegister))
        #expect(entered.isEarned && entered.earnedAt == game.now)

        // A later release adds a factory hull of its own: no pack, no series.
        let pipit = try #require(game.catalog.hulls[.pipit])
        let native = ShipHullDefinition(
            id: .init(rawValue: "hull.later-kite"), displayName: "Later Kite", builder: .kite, tier: .small,
            role: "Courier", hold: 18, tank: 90, price: 30_000, dealers: pipit.dealers, burns: pipit.burns,
            dryMass: pipit.dryMass, driveRating: pipit.driveRating, coastBias: pipit.coastBias,
            expressCost: pipit.expressCost, asset: pipit.asset, design: pipit.design
        )
        #expect(native.introduction == nil && !native.isSuccessor && !native.isFoundingModel)
        var later = game.catalog
        later.hulls[native.id] = native
        game.catalog = later
        let restored = try game.sleep(0).state
        try restored.checkCaptain(catalog: later)

        let register = restored.careerRegister(in: later)
        let base = try #require(register.distinction(.baseRegister))
        #expect(base.isEarned && base.earnedAt == entered.earnedAt && base.goal == founding.count && base.advancing.isEmpty)
        let all = try #require(register.distinction(.fullRegister))
        #expect(!all.isEarned && all.advancing == [native.id] && all.goal == founding.count + 1)
        let kite = try #require(register.distinction(.builderLine(.kite)))
        #expect(kite.isEarned && kite.outgrown && kite.advancing == [native.id])
        #expect(register.inService.contains(native.id))

        // Impossible founding entries are still caught in the larger catalog.
        var missing = restored
        missing.captain?.models?.wrappedValue.collected.remove(.init(rawValue: "hull.leviathan"))
        #expect(throws: CommandRejection.self) { try missing.checkCaptain(catalog: later) }
        missing.captain?.models?.wrappedValue.honors?[CareerDistinctionKey.baseRegister.rawValue] = nil
        try missing.checkCaptain(catalog: later)
        var forged = try OrderTestRun(sellSpare: false, origin: .ownName).state
        forged.captain?.models?.wrappedValue.honors = [CareerDistinctionKey.baseRegister.rawValue: forged.currentTime]
        #expect(throws: CommandRejection.self) { try forged.checkCaptain(catalog: later) }

        // Registering the new hull completes the full register on its own day.
        var finished = restored
        finished.recordPurchase(native.id, catalog: later)
        #expect(finished.careerRegister(in: later).distinction(.fullRegister)?.earnedAt == finished.currentTime)
        #expect(finished.careerRegister(in: later).distinction(.baseRegister)?.earnedAt == entered.earnedAt)
        try finished.checkCaptain(catalog: later)
    }

    @Test func aCatalogWithoutFoundingModelsCanStillHoldTheFullRegister() throws {
        let game = try OrderTestRun(sellSpare: false, origin: .ownName)
        let pipit = try #require(game.catalog.hulls[.pipit])
        func hull(_ id: String, _ builder: Shipbuilder) -> ShipHullDefinition {
            ShipHullDefinition(
                id: .init(rawValue: id), displayName: id, builder: builder, tier: .small,
                role: "Courier", hold: 18, tank: 90, price: 30_000, dealers: pipit.dealers, burns: pipit.burns,
                dryMass: pipit.dryMass, driveRating: pipit.driveRating, coastBias: pipit.coastBias,
                expressCost: pipit.expressCost, asset: pipit.asset, design: pipit.design
            )
        }
        var other = game.catalog
        for id in FoundingEdition.models { other.hulls[id] = nil }
        let hulls = [hull("hull.other-a", .kite), hull("hull.other-b", .kite)]
        for hull in hulls { other.hulls[hull.id] = hull }
        let issued = try #require(game.state.captain?.issued)
        var book = ModelBook()
        book.collected = Set(hulls.map(\.id))
        book.honors = [CareerDistinctionKey.fullRegister.rawValue: game.now]
        #expect(game.state.validHonors(book, issued: issued, catalog: other))
        book.honors = [CareerDistinctionKey.baseRegister.rawValue: game.now]
        #expect(!game.state.validHonors(book, issued: issued, catalog: other))
    }

    @Test func damagedHonorsAreRejected() throws {
        var game = try OrderTestRun(sellSpare: false, origin: .ownName)
        game.state.recordPurchase(gantry, catalog: game.catalog)
        try game.state.checkCaptain(catalog: game.catalog)
        let issued = try #require(game.state.captain?.issued)
        let trade = CareerDistinctionKey.firstTradeUp.rawValue
        let damage: [(honors: [String: GameTime]?, carried: [String]?)] = [
            ([:], nil),
            ([trade: game.now], []),
            (["line.Unknown Yard": game.now], nil),
            (["somethingElse": game.now], nil),
            ([trade: game.now.addingDays(1)], nil),
            ([trade: GameTime(elapsedSeconds: issued.elapsedSeconds - 1)], nil),
            // The collection could never have met these.
            ([CareerDistinctionKey.builderLine(.caldera).rawValue: game.now], nil),
            ([CareerDistinctionKey.fullRegister.rawValue: game.now], nil),
            (nil, [CareerDistinctionKey.baseRegister.rawValue]),
            (nil, [trade, trade]),
            (nil, [CareerDistinctionKey.everyBand.rawValue, trade].sorted().reversed()),
            ([trade: game.now], [trade]),
        ]
        for (honors, carried) in damage {
            var damaged = game.state
            damaged.captain?.models?.wrappedValue.honors = honors
            damaged.captain?.models?.wrappedValue.carried = carried
            #expect(throws: CommandRejection.self) { try damaged.checkCaptain(catalog: game.catalog) }
        }
        game.state.recordPurchase(.init(rawValue: "hull.swift"), catalog: game.catalog)
        var line = game.state
        line.captain?.models?.wrappedValue.honors = [CareerDistinctionKey.builderLine(.kite).rawValue: game.now]
        line.captain?.models?.wrappedValue.carried = [CareerDistinctionKey.everyBand.rawValue, trade].sorted()
        try line.checkCaptain(catalog: game.catalog)
    }
}
