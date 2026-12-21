import Foundation
import GameContent
import GameCore
import Testing
@testable import EconomyReport

/// The settlement survey excuses an empty listing only while the port's own
/// plant is visibly consuming it. Each case removes one piece of that
/// evidence from a real unattended history and expects a drought again.
struct PlantIntakeTests {
    /// World 31 in the Imports history, one year into the survey's unattended
    /// run (its second annual sample). Nothing here names a port or good.
    private func history() throws -> Playthrough {
        var game = try Playthrough(SettlementVisit.prospect.scenario(seed: 31))
        try game.send(.advanceTime(to: GameContent.newCareer.initialState.currentTime.addingDays(11 * 365)))
        return game
    }

    private func intake(_ item: CommodityID, at port: StationID, in game: Playthrough) throws -> EconomyModule.Recipe? {
        try plantIntake(of: item, at: port, in: game.state, catalog: game.catalog,
                        books: exchangeBooks(game.state, catalog: game.catalog))
    }

    /// Every listing the survey would excuse in this state, in a fixed order.
    private func fedInputs(_ game: Playthrough) throws -> [(port: StationID, item: CommodityID, recipe: EconomyModule.Recipe)] {
        let books = try exchangeBooks(game.state, catalog: game.catalog)
        var result: [(StationID, CommodityID, EconomyModule.Recipe)] = []
        for port in books.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            for item in books[port, default: [:]].keys.sorted(by: { $0.rawValue < $1.rawValue }) {
                if let recipe = try plantIntake(of: item, at: port, in: game.state, catalog: game.catalog, books: books) {
                    result.append((port, item, recipe))
                }
            }
        }
        return result
    }

    @Test func onlyAWorkingPlantWithARealSourceExcusesAnEmptyInput() throws {
        let game = try history()
        let fed = try fedInputs(game)
        #expect(!fed.isEmpty, "The shipped outer and Arcadia plants should be draining at least one input.")
        for (port, item, recipe) in fed {
            let label = "\(port.rawValue)/\(item.rawValue)"
            let books = try exchangeBooks(game.state, catalog: game.catalog)
            #expect(books[port]?[item]?.ask == nil && books[port]?[item]?.bid != nil, "\(label)")
            #expect(recipe.station == port && recipe.inputs.contains { $0.item == item }, "\(label)")

            // No throughput: nothing left for tomorrow's batch.
            var stranded = game
            stranded.state.markets[port]?.listings[item]?.stockMilli = 0
            #expect(try intake(item, at: port, in: stranded) == nil, "stranded \(label)")

            // The product warehouse is full, so the plant cannot run.
            var blocked = game
            let output = recipe.output.item
            let capacity = try #require(game.catalog.stations[port]?.marketRules[output]?.storageCapacity)
            blocked.state.markets[port]?.listings[output]?.stockMilli = capacity * 1_000
            #expect(try intake(item, at: port, in: blocked) == nil, "blocked \(label)")

            // Room for only half a shift: the plant still eats this input,
            // but a backed-up product line is not a healthy consumer.
            var congested = game
            congested.state.markets[port]?.listings[output]?.stockMilli =
                capacity * 1_000 - recipe.output.units * recipe.batchesMilliPerDay / 2
            let report = try #require(try congested.state.factories(at: port, catalog: game.catalog).first { $0.recipe.id == recipe.id })
            #expect(report.storageLimited && report.consumed(item) > 0, "congested \(label)")
            #expect(try intake(item, at: port, in: congested) == nil, "congested \(label)")

            // The exchange has no room to take a delivery.
            var cut = books
            let listed = try #require(cut[port]?[item])
            var cramped = listed.rule
            cramped.storageCapacity = 1
            cramped.targetStock = 1
            var half = MarketListing(stock: 0)
            half.stockMilli = 500
            cut[port]?[item] = try MarketPricing(rule: cramped, listing: half)
            #expect(cut[port]?[item]?.ask == nil && cut[port]?[item]?.bid == nil)
            #expect(try plantIntake(of: item, at: port, in: game.state, catalog: game.catalog, books: cut) == nil,
                    "no room \(label)")

            // Nobody else has a whole unit to bring here.
            var isolated = game
            for other in game.catalog.stations.keys where other != port {
                if let stock = isolated.state.markets[other]?.listings[item]?.stockMilli {
                    isolated.state.markets[other]?.listings[item]?.stockMilli = min(stock, 999)
                }
            }
            #expect(try intake(item, at: port, in: isolated) == nil, "isolated \(label)")

            // A second ingredient runs out, so this one sits unused.
            for other in recipe.inputs where other.item != item {
                var starved = game
                starved.state.markets[port]?.listings[other.item]?.stockMilli = 0
                #expect(try intake(item, at: port, in: starved) == nil, "starved of \(other.item.rawValue): \(label)")
            }

            // The port mines the good itself, so an empty board is a local shortage.
            var mined = game
            mined.catalog.stations[port]?.marketRules[item]?.productionMilliPerDay = 1
            #expect(try intake(item, at: port, in: mined) == nil, "mined \(label)")

            // The port also makes the good in a recipe of its own.
            let used = Set(recipe.inputs.map(\.item) + [recipe.output.item])
            let spare = try #require(game.catalog.commodities.keys.sorted { $0.rawValue < $1.rawValue }.first { !used.contains($0) })
            let module = """
            {"schemaVersion":1,"id":"test.local-\(port.rawValue)","products":[],"recipes":[
              {"id":"test.local.\(item.rawValue)","name":"Local line","station":"\(port.rawValue)",
               "inputs":[{"item":"\(spare.rawValue)","units":1}],"output":{"item":"\(item.rawValue)","units":1},
               "batchesMilliPerDay":1}
            ],"customers":[]}
            """
            var local = game
            local.catalog = try game.catalog.addingEconomy(Data(module.utf8))
            #expect(try local.state.factories(at: port, catalog: local.catalog).contains { $0.recipe.id == recipe.id && $0.consumed(item) > 0 })
            #expect(try intake(item, at: port, in: local) == nil, "made locally \(label)")
        }

        // Every way a port can make a good counts as local, so none is an
        // import, even where the content gives that good no authored output.
        var catalog = game.catalog
        for port in catalog.stations.keys {
            for item in catalog.stations[port]?.marketRules.keys.map({ $0 }) ?? [] {
                catalog.stations[port]?.marketRules[item]?.productionMilliPerDay = 0
            }
        }
        var makers = catalog.economyRecipes.values.flatMap { $0.map { ($0.station, $0.output.item) } }
        makers += catalog.workshops.map { ($0.station, $0.recipe.output) } + catalog.industries.map { ($0.station, $0.output) }
        makers += catalog.settlements.map { ($0.key, $0.value.recipe.output) } + catalog.projects.map { ($0.key, $0.value.production.output) }
        #expect(!catalog.workshops.isEmpty && !catalog.industries.isEmpty && !catalog.settlements.isEmpty && !catalog.projects.isEmpty)
        for (port, good) in makers { #expect(localGoods(at: port, in: catalog).contains(good), "\(port.rawValue)/\(good.rawValue)") }

        // An empty good that no recipe at its port consumes is never excused.
        for (port, station) in game.catalog.stations.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            for item in station.marketRules.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
                let used = game.catalog.economyRecipes[port]?.contains { $0.inputs.contains { $0.item == item } } == true
                guard !used else { continue }
                var empty = game
                empty.state.markets[port]?.listings[item]?.stockMilli = 0
                #expect(try intake(item, at: port, in: empty) == nil, "\(port.rawValue)/\(item.rawValue)")
            }
        }
    }

    /// Years between the 25-year checkpoints sample prices only, so these
    /// runs exercise the drought guard without the starter fleet.
    private func sample(_ states: [Playthrough]) throws -> NetworkSample {
        var sample = NetworkSample()
        for (year, game) in states.enumerated() { try sample.visit(game, year: year + 1) }
        return sample
    }

    @Test func aStalledPlantStillFailsTheFiveYearDroughtGuard() throws {
        let game = try history()
        let (port, item, _) = try #require(try fedInputs(game).first)
        let name = try #require(game.catalog.commodities[item]?.displayName)
        var stalled = game
        stalled.state.markets[port]?.listings[item]?.stockMilli = 0
        var stocked = game
        let target = try #require(game.catalog.stations[port]?.marketRules[item]?.targetStock)
        stocked.state.markets[port]?.listings[item] = MarketListing(stock: target)

        // A working plant is reported, not failed.
        let healthy = try sample(Array(repeating: game, count: 6))
        try healthy.validate()
        let entries = healthy.plantFed.split(separator: ";"), expected = try fedInputs(game).count
        #expect(entries.count == expected && entries.allSatisfy { $0.hasSuffix(" 6") }, "\(healthy.plantFed)")

        // Five stalled years in a row fail; four do not.
        let five = try sample(Array(repeating: stalled, count: 5))
        #expect(throws: ProbeError.self) { try five.validate() }
        #expect(five.drought.hasSuffix("/ \(name) through Y5"), "\(five.drought)")
        try sample(Array(repeating: stalled, count: 4)).validate()

        // A plant-fed year pauses the count without clearing it.
        let interrupted = try sample([stalled, stalled, game, stalled, game, stalled, stalled])
        #expect(throws: ProbeError.self) { try interrupted.validate() }
        #expect(interrupted.drought.hasSuffix("/ \(name) through Y7"), "\(interrupted.drought)")

        // Only a whole unit for sale ends the spell.
        try sample([stalled, stalled, stalled, stocked, stalled, stalled, stalled]).validate()
    }
}
